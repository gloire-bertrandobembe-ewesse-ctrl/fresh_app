import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:camera/camera.dart' as camera;
import 'package:flutter/foundation.dart' show Uint8List, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;
import 'package:url_launcher/url_launcher.dart';

import 'expiration_date_parser.dart';

const Color _neonBackground = Color(0xFFFFFFFF);
const Color _neonSurface = Color(0xFFFFFFFF);
const Color _neonPrimary = Color(0xFF348A45);
const Color _neonText = Color(0xFF18251C);
const Color _neonMutedText = Color(0xFF66736A);
const Color _neonBorder = Color(0xFFDDE7DF);
const int _upcomingExpirationThresholdDays = 10;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const FreshoApp());
  unawaited(_initializeExpiryNotifications());
}

Future<void> _initializeExpiryNotifications() async {
  try {
    await _expiryNotificationService.initialize();
  } on Exception catch (error, stackTrace) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stackTrace,
        library: 'Fresho startup',
        context: ErrorDescription(
          'while initializing optional expiry notifications',
        ),
      ),
    );
  }
}

final _expiryNotificationService = _ExpiryNotificationService();

class _ExpiryNotificationService {
  static const _channelId = 'product_expiry';
  static const _channelName = 'Expiration des produits';
  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  Future<void> initialize() async {
    // Local notifications and the device timezone lookup have no web
    // implementation; on web the browser reports "UTC", which crashed here.
    if (kIsWeb) return;
    tz_data.initializeTimeZones();
    final localTimezone = await FlutterTimezone.getLocalTimezone();
    tz.setLocalLocation(tz.getLocation(localTimezone.identifier));
    await _notifications.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
    );
    _initialized = true;
  }

  Future<ExpiryNotificationResult> scheduleFor(FridgeProduct product) async {
    if (!_initialized) return ExpiryNotificationResult.notNeeded;
    final expirationDate = _parseExpirationDate(product.expirationDate);
    if (expirationDate == null) return ExpiryNotificationResult.notNeeded;

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final expirationDay = DateTime(
      expirationDate.year,
      expirationDate.month,
      expirationDate.day,
    );
    final daysUntilExpiration = expirationDay.difference(today).inDays;
    if (daysUntilExpiration < 0) return ExpiryNotificationResult.notNeeded;

    final androidNotifications = _notifications
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    final permissionGranted = Platform.isAndroid
        ? await androidNotifications?.requestNotificationsPermission() ?? false
        : Platform.isIOS
        ? await _notifications
                  .resolvePlatformSpecificImplementation<
                    IOSFlutterLocalNotificationsPlugin
                  >()
                  ?.requestPermissions(alert: true, badge: true, sound: true) ??
              false
        : false;
    if (!permissionGranted) {
      return ExpiryNotificationResult.permissionDenied;
    }

    final reminderTime = tz.TZDateTime(
      tz.local,
      expirationDay.year,
      expirationDay.month,
      expirationDay.day,
      9,
    ).subtract(const Duration(days: 5));
    final notificationDetails = NotificationDetails(
      android: const AndroidNotificationDetails(
        _channelId,
        _channelName,
        channelDescription:
            'Rappels lorsque les produits approchent de leur expiration.',
        importance: Importance.high,
        priority: Priority.high,
      ),
      iOS: const DarwinNotificationDetails(),
    );

    if (!reminderTime.isAfter(tz.TZDateTime.now(tz.local))) {
      await _notifications.show(
        id: product.notificationId,
        title: 'Produit bientôt périmé',
        body: '${product.name} expire dans moins de 5 jours.',
        notificationDetails: notificationDetails,
      );
    } else {
      await _notifications.zonedSchedule(
        id: product.notificationId,
        title: 'Produit bientôt périmé',
        body: '${product.name} expire dans moins de 5 jours.',
        scheduledDate: reminderTime,
        notificationDetails: notificationDetails,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      );
    }

    return ExpiryNotificationResult.scheduled;
  }

  Future<void> cancelAll() async {
    if (_initialized) await _notifications.cancelAll();
  }
}

enum ExpiryNotificationResult { scheduled, permissionDenied, notNeeded }

enum FreshoTheme { classic, darkOrange, whiteOrange }

enum FreshoLanguage { french, english }

class FreshoApp extends StatefulWidget {
  const FreshoApp({super.key});

  @override
  State<FreshoApp> createState() => _FreshoAppState();
}

class _FreshoAppState extends State<FreshoApp> {
  final GlobalKey<ScaffoldMessengerState> _scaffoldMessengerKey =
      GlobalKey<ScaffoldMessengerState>();
  static const _themeKey = 'fresho_theme';
  static const _languageKey = 'fresho_language';
  static const _notificationsKey = 'fresho_notifications_enabled';
  static const _onboardingCompletedKey = 'fresho_onboarding_completed';
  static const _profileNameKey = 'fresho_profile_name';
  static const _profileAvatarKey = 'fresho_profile_avatar';
  static const _fridgeNameKey = 'fresho_fridge_name';
  static const _dietProfileKey = 'fresho_diet_profile';
  static const _profileConfiguredKey = 'fresho_profile_configured';
  static const _firstProductAddedKey = 'fresho_first_product_added';

  FreshoTheme _selectedTheme = FreshoTheme.classic;
  FreshoLanguage _language = FreshoLanguage.french;
  bool _notificationsEnabled = true;
  bool _onboardingCompleted = false;
  String _profileName = '';
  String? _profileAvatarData;
  String _fridgeName = 'My Fridge';
  String _dietProfile = 'Passe-partout';
  bool _firstProductAdded = true;
  bool _welcomeDismissed = false;
  late final Future<void> _settingsLoadFuture;

  @override
  void initState() {
    super.initState();
    _settingsLoadFuture = _loadSettings();
  }

  Future<void> _loadSettings() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        _selectedTheme = FreshoTheme.values.firstWhere(
          (theme) => theme.name == preferences.getString(_themeKey),
          orElse: () => FreshoTheme.classic,
        );
        _language = FreshoLanguage.values.firstWhere(
          (language) => language.name == preferences.getString(_languageKey),
          orElse: () => FreshoLanguage.french,
        );
        _notificationsEnabled = preferences.getBool(_notificationsKey) ?? true;
        _onboardingCompleted =
            preferences.getBool(_onboardingCompletedKey) ?? false;
        _profileName = preferences.getString(_profileNameKey) ?? '';
        _profileAvatarData = preferences.getString(_profileAvatarKey);
        _fridgeName = preferences.getString(_fridgeNameKey) ?? 'My Fridge';
        _dietProfile =
            preferences.getString(_dietProfileKey) ?? 'Passe-partout';
        _firstProductAdded =
            preferences.getBool(_firstProductAddedKey) ??
            (preferences.getBool(_profileConfiguredKey) != true);
      });
    } on Exception catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'Fresho settings',
          context: ErrorDescription('while loading saved preferences'),
        ),
      );
      if (!mounted) return;
      _scaffoldMessengerKey.currentState?.showSnackBar(
        const SnackBar(
          content: Text(
            'Impossible de charger les préférences. Les réglages par défaut sont utilisés.',
          ),
        ),
      );
      if (mounted) {
        setState(() => _onboardingCompleted = false);
      }
    }
  }

  Future<bool> _completeOnboarding({
    required String profileName,
    required String fridgeName,
    required String dietProfile,
    Uint8List? avatarBytes,
  }) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final avatarData = avatarBytes == null ? null : base64Encode(avatarBytes);
      final savedName = await preferences.setString(
        _profileNameKey,
        profileName,
      );
      final savedAvatar = avatarData == null
          ? await preferences.remove(_profileAvatarKey)
          : await preferences.setString(_profileAvatarKey, avatarData);
      final savedFridge = await preferences.setString(
        _fridgeNameKey,
        fridgeName,
      );
      final savedDiet = await preferences.setString(
        _dietProfileKey,
        dietProfile,
      );
      final savedProfile = await preferences.setBool(
        _profileConfiguredKey,
        true,
      );
      final savedFirstProduct = await preferences.setBool(
        _firstProductAddedKey,
        false,
      );
      final savedCompletion = await preferences.setBool(
        _onboardingCompletedKey,
        true,
      );
      if (!savedName ||
          !savedAvatar ||
          !savedFridge ||
          !savedDiet ||
          !savedProfile ||
          !savedFirstProduct ||
          !savedCompletion) {
        throw Exception('Onboarding data was not saved.');
      }
      if (!mounted) return false;
      setState(() {
        _profileName = profileName;
        _profileAvatarData = avatarData;
        _fridgeName = fridgeName;
        _dietProfile = dietProfile;
        _firstProductAdded = false;
        _onboardingCompleted = true;
      });
      return true;
    } on Exception catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'Fresho onboarding',
          context: ErrorDescription('while saving onboarding completion'),
        ),
      );
      if (!mounted) return false;
      _scaffoldMessengerKey.currentState?.showSnackBar(
        const SnackBar(
          content: Text(
            'Impossible d’enregistrer la fin de la présentation. Réessayez.',
          ),
        ),
      );
      return false;
    }
  }

  Future<void> _markFirstProductAdded() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved = await preferences.setBool(_firstProductAddedKey, true);
      if (!saved) {
        throw Exception('First product state was not saved.');
      }
      if (mounted) setState(() => _firstProductAdded = true);
    } on Exception catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'Fresho onboarding',
          context: ErrorDescription('while saving first product completion'),
        ),
      );
      if (!mounted) return;
      _scaffoldMessengerKey.currentState?.showSnackBar(
        const SnackBar(
          content: Text(
            'Le produit est ajouté, mais cette étape n’a pas pu être enregistrée.',
          ),
        ),
      );
    }
  }

  Future<void> _setTheme(FreshoTheme theme) async {
    setState(() => _selectedTheme = theme);
    await _persistPreference(_themeKey, theme.name);
  }

  Future<void> _setLanguage(FreshoLanguage language) async {
    setState(() => _language = language);
    await _persistPreference(_languageKey, language.name);
  }

  Future<void> _setNotificationsEnabled(bool enabled) async {
    setState(() => _notificationsEnabled = enabled);
    await _persistPreference(_notificationsKey, enabled);
    if (!enabled) {
      await _expiryNotificationService.cancelAll();
    }
  }

  Future<void> _persistPreference(String key, Object value) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved = switch (value) {
        String stringValue => await preferences.setString(key, stringValue),
        bool boolValue => await preferences.setBool(key, boolValue),
        _ => throw ArgumentError.value(
          value,
          'value',
          'Unsupported preference',
        ),
      };
      if (!saved) {
        throw Exception('Preference storage reported a failed write.');
      }
    } on Exception catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'Fresho settings',
          context: ErrorDescription('while saving a preference'),
        ),
      );
      if (!mounted) return;
      _scaffoldMessengerKey.currentState?.showSnackBar(
        const SnackBar(
          content: Text(
            'Le réglage est actif, mais n’a pas pu être enregistré sur cet appareil.',
          ),
        ),
      );
    }
  }

  ThemeData _themeData() {
    final isDark = _selectedTheme == FreshoTheme.darkOrange;
    final primary = _selectedTheme == FreshoTheme.classic
        ? const Color(0xFF348A45)
        : const Color(0xFFE98222);
    final background = isDark ? const Color(0xFF171B18) : Colors.white;
    final foreground = isDark
        ? const Color(0xFFF6F4EF)
        : const Color(0xFF18251C);
    final muted = isDark ? const Color(0xFFB8C2BA) : const Color(0xFF66736A);
    final border = isDark ? const Color(0xFF39443C) : const Color(0xFFDDE7DF);

    return ThemeData(
      useMaterial3: true,
      brightness: isDark ? Brightness.dark : Brightness.light,
      scaffoldBackgroundColor: background,
      colorScheme: ColorScheme.fromSeed(
        seedColor: primary,
        brightness: isDark ? Brightness.dark : Brightness.light,
        surface: isDark ? const Color(0xFF222923) : Colors.white,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        foregroundColor: foreground,
        elevation: 0,
      ),
      inputDecorationTheme: InputDecorationTheme(
        hintStyle: TextStyle(color: muted),
        prefixIconColor: primary,
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: primary, width: 1.5),
        ),
      ),
      textTheme:
          GoogleFonts.manropeTextTheme(
            ThemeData(
              brightness: isDark ? Brightness.dark : Brightness.light,
            ).textTheme,
          ).copyWith(
            displayLarge: GoogleFonts.fraunces(
              textStyle: TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w700,
                color: foreground,
              ),
            ),
            headlineLarge: GoogleFonts.fraunces(
              textStyle: TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w700,
                color: foreground,
              ),
            ),
            titleLarge: GoogleFonts.fraunces(
              textStyle: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w700,
                color: foreground,
              ),
            ),
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Fresh App',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: _scaffoldMessengerKey,
      theme: _themeData(),
      locale: Locale(_language == FreshoLanguage.french ? 'fr' : 'en'),
      supportedLocales: const [Locale('fr'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: FutureBuilder<void>(
        future: _settingsLoadFuture,
        builder: (context, snapshot) {
          if (!_welcomeDismissed) {
            return _FreshoWelcomeScreen(
              onStart: () => setState(() => _welcomeDismissed = true),
            );
          }
          if (snapshot.connectionState != ConnectionState.done) {
            return const _FreshoStartupScreen();
          }
          if (!_onboardingCompleted) {
            return _FreshoOnboardingScreen(onComplete: _completeOnboarding);
          }
          return FreshoNavigationShell(
            notificationsEnabled: _notificationsEnabled,
            selectedTheme: _selectedTheme,
            language: _language,
            userName: _profileName,
            avatarData: _profileAvatarData,
            fridgeName: _fridgeName,
            dietProfile: _dietProfile,
            firstProductSetup: !_firstProductAdded,
            onFirstProductAdded: _markFirstProductAdded,
            onNotificationsChanged: _setNotificationsEnabled,
            onThemeChanged: _setTheme,
            onLanguageChanged: _setLanguage,
          );
        },
      ),
    );
  }
}

class _FreshoStartupScreen extends StatelessWidget {
  const _FreshoStartupScreen();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: Color(0xFF348A45),
      body: Center(
        child: Image(
          image: AssetImage('logo/Fresh App Harvest Logo.png'),
          width: 220,
          height: 220,
          fit: BoxFit.contain,
          semanticLabel: 'Logo Fresho',
        ),
      ),
    );
  }
}

class _FreshoWelcomeScreen extends StatelessWidget {
  static const _green = Color(0xFF348A45);
  final VoidCallback onStart;

  const _FreshoWelcomeScreen({required this.onStart});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _green,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 36, 28, 28),
          child: Column(
            children: [
              const Spacer(),
              const Image(
                image: AssetImage('logo/Fresh App Harvest Logo.png'),
                width: 250,
                height: 250,
                fit: BoxFit.contain,
                semanticLabel: 'Logo Fresho',
              ),
              const SizedBox(height: 32),
              Text(
                'Ton frigo,\nanti gaspi',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineLarge?.copyWith(
                  color: Colors.white,
                  fontSize: 36,
                  height: 1.15,
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'Garde tes produits frais et savoure-les au bon moment.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Color(0xFFE7F5E9),
                  fontSize: 16,
                  height: 1.5,
                ),
              ),
              const Spacer(),
              SizedBox(
                width: double.infinity,
                height: 58,
                child: FilledButton(
                  key: const ValueKey('fresho-onboarding-start'),
                  onPressed: onStart,
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: _green,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                  ),
                  child: const Text(
                    'Commencer',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FreshoOnboardingScreen extends StatefulWidget {
  final Future<bool> Function({
    required String profileName,
    required String fridgeName,
    required String dietProfile,
    Uint8List? avatarBytes,
  })
  onComplete;

  const _FreshoOnboardingScreen({required this.onComplete});

  @override
  State<_FreshoOnboardingScreen> createState() =>
      _FreshoOnboardingScreenState();
}

class _FreshoOnboardingScreenState extends State<_FreshoOnboardingScreen> {
  static const _green = Color(0xFF348A45);
  static const _fridgeSuggestions = [
    'Le Frigo gourmand',
    'Frigo fraîcheur',
    'Le petit garde-manger',
    'Frigo malin',
    'La boîte à délices',
  ];
  static const _slides = [
    (
      title: 'Scanne tes produits',
      description:
          'Ajoute facilement tes aliments en scannant leur code-barres.',
      icon: Icons.document_scanner_rounded,
    ),
    (
      title: 'Suis leur fraîcheur',
      description: 'Repère leur fraîcheur d’un coup d’œil, du vert au rouge.',
      icon: Icons.eco_rounded,
    ),
    (
      title: 'Cuisine avec ce qui expire bientôt',
      description:
          'Trouve des idées de recettes et profite de tes aliments à temps.',
      icon: Icons.restaurant_menu_rounded,
    ),
  ];

  final PageController _pageController = PageController();
  final TextEditingController _profileNameController = TextEditingController();
  final TextEditingController _fridgeNameController = TextEditingController(
    text: _fridgeSuggestions.first,
  );
  final ImagePicker _imagePicker = ImagePicker();
  Uint8List? _avatarBytes;
  int _currentPage = 0;
  String _dietProfile = 'Passe-partout';
  bool _isCompleting = false;

  @override
  void dispose() {
    _pageController.dispose();
    _profileNameController.dispose();
    _fridgeNameController.dispose();
    super.dispose();
  }

  Future<void> _finishOnboarding() async {
    if (_isCompleting) return;
    setState(() => _isCompleting = true);
    final completed = await widget.onComplete(
      profileName: _profileNameController.text.trim(),
      fridgeName: _fridgeNameController.text.trim(),
      dietProfile: _dietProfile,
      avatarBytes: _avatarBytes,
    );
    if (mounted) setState(() => _isCompleting = !completed);
  }

  Future<void> _nextSlide() async {
    if (_currentPage < _slides.length - 1) {
      await _pageController.nextPage(
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOut,
      );
      return;
    }
    if (_currentPage == _slides.length - 1) {
      await _pageController.nextPage(
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOut,
      );
      return;
    }
    if (_currentPage == _slides.length) {
      if (_profileNameController.text.trim().isEmpty) {
        _showStepError('Entre ton prénom ou ton pseudo pour continuer.');
        return;
      }
    } else if (_currentPage == _slides.length + 1 &&
        _fridgeNameController.text.trim().isEmpty) {
      _showStepError('Choisis un nom pour ton frigo.');
      return;
    } else if (_currentPage == _slides.length + 2) {
      await _finishOnboarding();
      return;
    }
    await _pageController.nextPage(
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOut,
    );
  }

  void _skipTutorial() {
    _pageController.animateToPage(
      _slides.length,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOut,
    );
  }

  void _showStepError(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _chooseAvatar() async {
    try {
      final image = await _imagePicker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 85,
      );
      if (image == null) return;
      final bytes = await image.readAsBytes();
      if (mounted) setState(() => _avatarBytes = bytes);
    } on PlatformException catch (error) {
      if (!mounted) return;
      _showStepError(
        'Impossible de choisir la photo : ${error.message ?? error.code}',
      );
    } on MissingPluginException catch (error) {
      if (!mounted) return;
      _showStepError(
        'La sélection de photo est indisponible : ${error.message}',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF7FAF7),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 16, 0),
              child: Row(
                children: [
                  const Image(
                    image: AssetImage('logo/Fresh App Harvest Logo.png'),
                    width: 46,
                    height: 46,
                    fit: BoxFit.contain,
                    semanticLabel: 'Logo Fresho',
                  ),
                  const Spacer(),
                  if (_currentPage < _slides.length)
                    TextButton(
                      key: const ValueKey('fresho-onboarding-skip'),
                      onPressed: _isCompleting ? null : _skipTutorial,
                      child: const Text('Passer'),
                    ),
                ],
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _pageController,
                itemCount: _slides.length + 3,
                onPageChanged: (index) => setState(() => _currentPage = index),
                itemBuilder: (context, index) {
                  if (index >= _slides.length) {
                    return _buildProfileSetupPage(context, index);
                  }
                  final page = _slides[index];
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 28),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _OnboardingSlideIllustration(
                          index: index,
                          icon: page.icon,
                        ),
                        const SizedBox(height: 44),
                        Text(
                          page.title,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.headlineLarge
                              ?.copyWith(fontSize: 29, height: 1.2),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          page.description,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyLarge
                              ?.copyWith(
                                color: const Color(0xFF66736A),
                                height: 1.5,
                              ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(
                      _slides.length + 3,
                      (index) => AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        width: index == _currentPage ? 24 : 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: index == _currentPage
                              ? _green
                              : const Color(0xFFD8E4DA),
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 22),
                  SizedBox(
                    width: double.infinity,
                    height: 56,
                    child: FilledButton(
                      key: const ValueKey('fresho-onboarding-next'),
                      onPressed: _isCompleting ? null : _nextSlide,
                      style: FilledButton.styleFrom(
                        backgroundColor: _green,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                      child: _isCompleting
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Text(
                              _currentPage == _slides.length + 2
                                  ? 'Enregistrer et ajouter mon premier produit'
                                  : _currentPage < _slides.length
                                  ? 'Suivant'
                                  : 'Continuer',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProfileSetupPage(BuildContext context, int pageIndex) {
    final step = pageIndex - _slides.length;
    final title = switch (step) {
      0 => 'Créons ton profil',
      1 => 'Comment s’appelle ton frigo ?',
      _ => 'Ton profil alimentaire',
    };
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 28, 28, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            textAlign: TextAlign.center,
            style: Theme.of(
              context,
            ).textTheme.headlineLarge?.copyWith(fontSize: 28),
          ),
          const SizedBox(height: 12),
          Text(
            switch (step) {
              0 => 'Comment veux-tu qu’on t’appelle dans Fresho ?',
              1 => 'Choisis un surnom ou invente le tien.',
              _ => 'On s’en servira pour te proposer des recettes adaptées.',
            },
            textAlign: TextAlign.center,
            style: Theme.of(
              context,
            ).textTheme.bodyLarge?.copyWith(color: const Color(0xFF66736A)),
          ),
          const SizedBox(height: 28),
          if (step == 0) ...[
            Center(
              child: GestureDetector(
                onTap: _chooseAvatar,
                child: CircleAvatar(
                  key: const ValueKey('fresho-onboarding-avatar'),
                  radius: 48,
                  backgroundColor: const Color(0xFFE9F4EB),
                  backgroundImage: _avatarBytes == null
                      ? null
                      : MemoryImage(_avatarBytes!),
                  child: _avatarBytes == null
                      ? const Icon(
                          Icons.add_a_photo_outlined,
                          color: _green,
                          size: 30,
                        )
                      : null,
                ),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Ajouter un avatar (facultatif)',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFF66736A)),
            ),
            const SizedBox(height: 24),
            TextField(
              key: const ValueKey('fresho-profile-name'),
              controller: _profileNameController,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(
                labelText: 'Prénom ou pseudo',
                hintText: 'Ex. Alex',
                border: OutlineInputBorder(),
              ),
            ),
          ] else if (step == 1) ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: _fridgeSuggestions.map((name) {
                final selected = _fridgeNameController.text == name;
                return ChoiceChip(
                  key: ValueKey('fresho-fridge-suggestion-$name'),
                  label: Text(name),
                  selected: selected,
                  onSelected: (_) => setState(() {
                    _fridgeNameController.text = name;
                  }),
                );
              }).toList(),
            ),
            const SizedBox(height: 22),
            TextField(
              key: const ValueKey('fresho-fridge-name'),
              controller: _fridgeNameController,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.done,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Ou donne-lui un autre nom',
                hintText: 'Ex. Le Frigo gourmand',
                border: OutlineInputBorder(),
              ),
            ),
          ] else ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _recipeCategories.map((category) {
                return ChoiceChip(
                  key: ValueKey('fresho-diet-${category.name}'),
                  label: Text(category.name),
                  selected: _dietProfile == category.name,
                  onSelected: (_) =>
                      setState(() => _dietProfile = category.name),
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }
}

class _OnboardingSlideIllustration extends StatelessWidget {
  final int index;
  final IconData icon;

  const _OnboardingSlideIllustration({required this.index, required this.icon});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 220,
      height: 220,
      decoration: const BoxDecoration(
        color: Color(0xFFE9F4EB),
        shape: BoxShape.circle,
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(icon, size: 96, color: const Color(0xFF348A45)),
          if (index == 1)
            Positioned(
              bottom: 46,
              child: Container(
                width: 132,
                height: 12,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  gradient: const LinearGradient(
                    colors: [
                      Color(0xFF348A45),
                      Color(0xFFE2B400),
                      Color(0xFFE98222),
                      Color(0xFFD93434),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class FreshoNavigationShell extends StatefulWidget {
  final bool notificationsEnabled;
  final FreshoTheme selectedTheme;
  final FreshoLanguage language;
  final String userName;
  final String? avatarData;
  final String fridgeName;
  final String dietProfile;
  final bool firstProductSetup;
  final Future<void> Function()? onFirstProductAdded;
  final Future<void> Function(bool)? onNotificationsChanged;
  final Future<void> Function(FreshoTheme)? onThemeChanged;
  final Future<void> Function(FreshoLanguage)? onLanguageChanged;

  const FreshoNavigationShell({
    super.key,
    this.notificationsEnabled = true,
    this.selectedTheme = FreshoTheme.classic,
    this.language = FreshoLanguage.french,
    this.userName = '',
    this.avatarData,
    this.fridgeName = 'My Fridge',
    this.dietProfile = 'Passe-partout',
    this.firstProductSetup = false,
    this.onFirstProductAdded,
    this.onNotificationsChanged,
    this.onThemeChanged,
    this.onLanguageChanged,
  });

  @override
  State<FreshoNavigationShell> createState() => _FreshoNavigationShellState();
}

class _FreshoNavigationShellState extends State<FreshoNavigationShell> {
  late int selectedIndex;
  late bool _isFirstProductSetup;
  late String _greeting;
  final List<FridgeProduct> fridgeProducts = [];
  static const String _productsKey = 'fresho_fridge_products';
  late final Future<void> _productsLoadFuture;
  Future<void> _productSaveQueue = Future<void>.value();
  bool _productsLoaded = false;

  @override
  void initState() {
    super.initState();
    _isFirstProductSetup = widget.firstProductSetup;
    selectedIndex = _isFirstProductSetup ? 2 : 0;
    _greeting = _greetingFor(widget.userName);
    _productsLoadFuture = _loadProducts();
  }

  Future<void> _loadProducts() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final storedProducts = preferences.getString(_productsKey);
      final products = storedProducts == null
          ? <FridgeProduct>[]
          : (jsonDecode(storedProducts) as List<dynamic>)
                .map(FridgeProduct.fromJson)
                .toList();
      if (!mounted) return;
      setState(() {
        fridgeProducts.addAll(products);
        _productsLoaded = true;
        if (products.isNotEmpty) _isFirstProductSetup = false;
        selectedIndex = _isFirstProductSetup ? 2 : 0;
      });
    } catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'Fresho products',
          context: ErrorDescription('while loading saved products'),
        ),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Impossible de charger les produits enregistrés sur cet appareil.',
          ),
        ),
      );
    }
  }

  Future<void> _saveProducts(List<FridgeProduct> products) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved = await preferences.setString(
        _productsKey,
        jsonEncode(products.map((product) => product.toJson()).toList()),
      );
      if (!saved) throw StateError('Product storage reported a failed write.');
    } catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'Fresho products',
          context: ErrorDescription('while saving products'),
        ),
      );
      throw const _ProductPersistenceException();
    }
  }

  Future<void> _handleNotificationsChanged(bool enabled) async {
    await widget.onNotificationsChanged?.call(enabled);
    if (enabled) {
      await Future.wait(
        fridgeProducts.map(_expiryNotificationService.scheduleFor),
      );
    }
  }

  Future<ExpiryNotificationResult> _addProduct(FridgeProduct product) async {
    await _productsLoadFuture;
    if (!_productsLoaded) throw const _ProductPersistenceException();
    final wasFirstProduct = fridgeProducts.isEmpty;
    final previousWrite = _productSaveQueue;
    final writeFinished = Completer<void>();
    _productSaveQueue = writeFinished.future;
    try {
      await previousWrite;
      await _saveProducts([product, ...fridgeProducts]);
      if (!mounted) return ExpiryNotificationResult.notNeeded;
      setState(() {
        fridgeProducts.insert(0, product);
        selectedIndex = 1;
        _isFirstProductSetup = false;
      });
    } finally {
      writeFinished.complete();
    }
    if (wasFirstProduct) await widget.onFirstProductAdded?.call();
    if (!widget.notificationsEnabled) return ExpiryNotificationResult.notNeeded;
    return _expiryNotificationService.scheduleFor(product);
  }

  int _globalFreshness() {
    final freshnessValues = fridgeProducts
        .map((product) => _freshnessFromExpiration(product.expirationDate))
        .toList();
    if (freshnessValues.isEmpty) return 0;
    return (freshnessValues.reduce((total, value) => total + value) /
            freshnessValues.length)
        .round();
  }

  String _greetingFor(String name) {
    if (name.trim().isEmpty) return 'Bonjour 👋';
    return 'Salut ${name.trim()} 👋';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: selectedIndex,
        children: [
          DashboardScreen(
            productCount: fridgeProducts.length,
            freshnessPercent: _globalFreshness(),
            greeting: _greeting,
            fridgeName: widget.fridgeName,
            avatarData: widget.avatarData,
            addedProducts: fridgeProducts
                .map(
                  (product) => (
                    name: product.name,
                    brand: product.brand,
                    category: product.category,
                    addedDate: product.addedDate,
                    expirationDate: product.expirationDate,
                    imagePath: product.imagePath,
                    imageUrl: product.imageUrl,
                  ),
                )
                .toList(),
            onAlertsPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => AlertsScreen(
                  expiringProducts: fridgeProducts
                      .where(_expiresWithinFiveDays)
                      .toList(),
                ),
              ),
            ),
          ),
          ProductsScreen(addedProducts: fridgeProducts),
          AddProductScreen(
            onProductAdded: _addProduct,
            isFirstProduct: _isFirstProductSetup,
          ),
          RecipesScreen(initialProfile: widget.dietProfile),
          ProfileScreen(
            productCount: fridgeProducts.length,
            userName: widget.userName,
            avatarData: widget.avatarData,
            fridgeName: widget.fridgeName,
            dietProfile: widget.dietProfile,
            onFridgePressed: () => setState(() => selectedIndex = 1),
            notificationsEnabled: widget.notificationsEnabled,
            selectedTheme: widget.selectedTheme,
            language: widget.language,
            onNotificationsChanged: _handleNotificationsChanged,
            onThemeChanged: widget.onThemeChanged,
            onLanguageChanged: widget.onLanguageChanged,
          ),
        ],
      ),
      bottomNavigationBar: _isFirstProductSetup
          ? null
          : FreshoBottomBar(
              selectedIndex: selectedIndex,
              language: widget.language,
              onTap: (int value) {
                setState(() {
                  selectedIndex = value;
                });
              },
            ),
    );
  }
}

class FridgeProduct {
  final int notificationId;
  final String name;
  final String brand;
  final String category;
  final String addedDate;
  final String expirationDate;
  final String? imagePath;
  final String? imageUrl;

  const FridgeProduct({
    required this.notificationId,
    required this.name,
    this.brand = '',
    required this.category,
    required this.addedDate,
    required this.expirationDate,
    this.imagePath,
    this.imageUrl,
  });

  factory FridgeProduct.fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        value['notificationId'] is! int ||
        value['name'] is! String ||
        value['category'] is! String ||
        value['addedDate'] is! String ||
        value['expirationDate'] is! String ||
        (value['brand'] != null && value['brand'] is! String) ||
        (value['imagePath'] != null && value['imagePath'] is! String) ||
        (value['imageUrl'] != null && value['imageUrl'] is! String)) {
      throw const FormatException('Invalid saved product.');
    }
    return FridgeProduct(
      notificationId: value['notificationId'] as int,
      name: value['name'] as String,
      brand: value['brand'] as String? ?? '',
      category: value['category'] as String,
      addedDate: value['addedDate'] as String,
      expirationDate: value['expirationDate'] as String,
      imagePath: value['imagePath'] as String?,
      imageUrl: value['imageUrl'] as String?,
    );
  }

  Map<String, Object?> toJson() => {
    'notificationId': notificationId,
    'name': name,
    'brand': brand,
    'category': category,
    'addedDate': addedDate,
    'expirationDate': expirationDate,
    'imagePath': imagePath,
    'imageUrl': imageUrl,
  };
}

Widget _productImageContent({
  required String icon,
  required double size,
  double? width,
  double? height,
  String? imagePath,
  String? imageUrl,
}) {
  Widget fallback() => Center(
    child: Text(icon, style: TextStyle(fontSize: size * 0.52)),
  );

  if (imagePath != null && kIsWeb) {
    return Image.network(
      imagePath,
      fit: BoxFit.cover,
      width: width ?? size,
      height: height ?? size,
      errorBuilder: (_, _, _) => fallback(),
    );
  }
  if (imagePath != null) {
    return Image.file(
      File(imagePath),
      fit: BoxFit.cover,
      width: width ?? size,
      height: height ?? size,
      errorBuilder: (_, _, _) => fallback(),
    );
  }
  if (imageUrl != null) {
    return Image.network(
      imageUrl,
      fit: BoxFit.cover,
      width: width ?? size,
      height: height ?? size,
      errorBuilder: (_, _, _) => fallback(),
    );
  }
  return fallback();
}

class _ProductPersistenceException implements Exception {
  const _ProductPersistenceException();
}

DateTime? _parseExpirationDate(String expirationDate) {
  final parts = expirationDate.split('/');
  if (parts.length != 3) return null;
  final day = int.tryParse(parts[0]);
  final month = int.tryParse(parts[1]);
  final year = int.tryParse(parts[2]);
  if (day == null || month == null || year == null) return null;
  final date = DateTime(year, month, day);
  if (date.day != day || date.month != month || date.year != year) return null;
  return date;
}

int _daysUntilExpiration(String expirationDate) {
  final date = _parseExpirationDate(expirationDate);
  if (date == null) return -1;
  final today = DateTime.now();
  return DateTime(
    date.year,
    date.month,
    date.day,
  ).difference(DateTime(today.year, today.month, today.day)).inDays;
}

bool _expiresWithinFiveDays(FridgeProduct product) {
  final daysUntilExpiration = _daysUntilExpiration(product.expirationDate);
  return daysUntilExpiration >= 0 && daysUntilExpiration < 5;
}

int _freshnessFromExpiration(String expirationDate) {
  final date = _parseExpirationDate(expirationDate);
  if (date == null) return 0;
  return (date.difference(DateTime.now()).inDays * 5).clamp(0, 100);
}

Color _freshnessColor(int freshnessPercent) {
  if (freshnessPercent < 15) return const Color(0xFFD93434);
  if (freshnessPercent < 30) return const Color(0xFFE98222);
  if (freshnessPercent < 50) return const Color(0xFFE2B400);
  return const Color(0xFF348A45);
}

String _expirationStatus(int daysLeft) {
  if (daysLeft == 0) return 'Date de péremption atteinte';
  if (daysLeft < 0) return 'Date de péremption dépassée';
  if (daysLeft == 1) return 'Expire dans 1 jour';
  return 'Expire dans $daysLeft jours';
}

class FreshoBottomBar extends StatelessWidget {
  final int selectedIndex;
  final Function(int) onTap;
  final FreshoLanguage language;

  const FreshoBottomBar({
    super.key,
    required this.selectedIndex,
    required this.onTap,
    this.language = FreshoLanguage.french,
  });

  @override
  Widget build(BuildContext context) {
    final primaryColor = Theme.of(context).colorScheme.primary;
    return Container(
      height: 95,
      decoration: BoxDecoration(
        color: _neonSurface,
        border: const Border(top: BorderSide(color: Color(0xFFDDE7DF))),
        boxShadow: [
          BoxShadow(
            color: primaryColor.withValues(alpha: 0.08),
            blurRadius: 16,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: _BottomNavItem(
              label: language == FreshoLanguage.french ? 'Accueil' : 'Home',
              icon: Icons.home_outlined,
              selected: selectedIndex == 0,
              onTap: () => onTap(0),
            ),
          ),
          Expanded(
            child: _BottomNavItem(
              label: language == FreshoLanguage.french
                  ? 'Produits'
                  : 'Products',
              icon: Icons.kitchen_outlined,
              selected: selectedIndex == 1,
              onTap: () => onTap(1),
            ),
          ),
          Expanded(
            child: SizedBox(
              height: 80,
              child: Center(
                child: GestureDetector(
                  onTap: () => onTap(2),
                  child: Container(
                    width: 66,
                    height: 66,
                    decoration: BoxDecoration(
                      color: primaryColor,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: primaryColor.withValues(alpha: 0.30),
                          blurRadius: 12,
                          offset: const Offset(0, 5),
                        ),
                      ],
                    ),
                    child: const Icon(
                      Icons.add,
                      color: _neonBackground,
                      size: 34,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: _BottomNavItem(
              label: language == FreshoLanguage.french ? 'Recettes' : 'Recipes',
              icon: Icons.menu_book_outlined,
              selected: selectedIndex == 3,
              onTap: () => onTap(3),
            ),
          ),
          Expanded(
            child: _BottomNavItem(
              label: language == FreshoLanguage.french ? 'Profil' : 'Profile',
              icon: Icons.person_outline_rounded,
              selected: selectedIndex == 4,
              onTap: () => onTap(4),
            ),
          ),
        ],
      ),
    );
  }
}

class _BottomNavItem extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _BottomNavItem({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final primaryColor = Theme.of(context).colorScheme.primary;
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: selected ? primaryColor : _neonMutedText, size: 27),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: selected ? primaryColor : _neonMutedText,
            ),
          ),
        ],
      ),
    );
  }
}

class _UpcomingProduct {
  final String name;
  final int daysLeft;
  final int progress;
  final String icon;
  final String brand;
  final String category;
  final String expirationDate;
  final String addedDate;
  final String? imagePath;
  final String? imageUrl;

  const _UpcomingProduct({
    required this.name,
    required this.daysLeft,
    required this.progress,
    required this.icon,
    required this.brand,
    required this.category,
    required this.expirationDate,
    required this.addedDate,
    this.imagePath,
    this.imageUrl,
  });
}

typedef DashboardProduct = ({
  String name,
  String brand,
  String category,
  String addedDate,
  String expirationDate,
  String? imagePath,
  String? imageUrl,
});

String _productCategoryIcon(String category) {
  if (category.startsWith('🥛')) return '🥛';
  if (category.startsWith('🥩')) return '🥩';
  if (category.startsWith('🐟')) return '🐟';
  if (category.startsWith('🥚')) return '🥚';
  if (category.startsWith('🥬')) return '🥬';
  if (category.startsWith('🍞')) return '🍞';
  if (category.startsWith('🧀')) return '🧀';
  if (category.startsWith('🥤')) return '🥤';
  return '📦';
}

class DashboardScreen extends StatelessWidget {
  final int productCount;
  final int freshnessPercent;
  final String greeting;
  final String fridgeName;
  final String? avatarData;
  final List<DashboardProduct> addedProducts;
  final VoidCallback? onAlertsPressed;

  const DashboardScreen({
    super.key,
    this.productCount = 0,
    this.freshnessPercent = 0,
    this.greeting = 'Bonjour 👋',
    this.fridgeName = 'My Fridge',
    this.avatarData,
    this.addedProducts = const [],
    this.onAlertsPressed,
  });

  @override
  Widget build(BuildContext context) {
    final upcomingProducts = addedProducts
        .map((product) {
          final daysLeft = _daysUntilExpiration(product.expirationDate);
          return _UpcomingProduct(
            name: product.name,
            daysLeft: daysLeft,
            progress: (daysLeft * 5).clamp(0, 100),
            icon: _productCategoryIcon(product.category),
            brand: product.brand,
            category: product.category,
            expirationDate: product.expirationDate,
            addedDate: product.addedDate,
            imagePath: product.imagePath,
            imageUrl: product.imageUrl,
          );
        })
        .where(
          (product) =>
              product.daysLeft >= 0 &&
              product.daysLeft < _upcomingExpirationThresholdDays,
        );

    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(22, 30, 22, 120),
        children: [
          Row(
            children: [
              Container(
                key: const ValueKey('fresho-home-logo'),
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: const Color(0xFFE9F4EB),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Image.asset(
                    'logo/Fresh App Harvest Logo.png',
                    fit: BoxFit.contain,
                    semanticLabel: 'Logo Fresh App',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      greeting,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                    Text(
                      fridgeName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: _neonMutedText,
                      ),
                    ),
                  ],
                ),
              ),
              if (avatarData != null) ...[
                Semantics(
                  label: 'Avatar de profil',
                  child: CircleAvatar(
                    radius: 18,
                    backgroundImage: MemoryImage(base64Decode(avatarData!)),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              IconButton(
                onPressed: onAlertsPressed,
                style: IconButton.styleFrom(
                  backgroundColor: _neonSurface,
                  foregroundColor: _neonPrimary,
                ),
                icon: const Icon(Icons.notifications_none_rounded),
              ),
            ],
          ),
          const SizedBox(height: 18),
          _DashboardControlCard(
            productCount: productCount,
            freshnessPercent: freshnessPercent,
          ),
          const SizedBox(height: 22),
          const Text(
            'À consommer bientôt',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              color: Color(0xFF18251C),
            ),
          ),
          const SizedBox(height: 16),
          if (upcomingProducts.isEmpty)
            const Text(
              'Aucun produit n’expire dans les prochains jours.',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: _neonMutedText,
              ),
            )
          else
            ...upcomingProducts.map(
              (product) => Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: _ProductCard(
                  name: product.name,
                  subtitle: product.daysLeft == 0
                      ? 'Expire aujourd’hui'
                      : 'Expire dans ${product.daysLeft} jours',
                  date: product.expirationDate,
                  daysLeft: product.daysLeft,
                  progress: product.progress,
                  color: _freshnessColor(product.progress),
                  icon: product.icon,
                  imagePath: product.imagePath,
                  imageUrl: product.imageUrl,
                  brand: product.brand,
                  category: product.category,
                  expirationDate: product.expirationDate,
                  addedDate: product.addedDate,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ProductDetailsScreen(
                        productName: product.name,
                        photoIcon: product.icon,
                        imagePath: product.imagePath,
                        imageUrl: product.imageUrl,
                        brand: product.brand,
                        category: product.category,
                        expirationDate: product.expirationDate,
                        addedDate: product.addedDate,
                        daysLeft: product.daysLeft,
                        progressValue: product.progress / 100,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DashboardControlCard extends StatelessWidget {
  final int productCount;
  final int freshnessPercent;

  const _DashboardControlCard({
    required this.productCount,
    required this.freshnessPercent,
  });

  @override
  Widget build(BuildContext context) {
    final statusColor = _freshnessColor(freshnessPercent);
    final statusTitle = freshnessPercent >= 50
        ? 'Tout est sous contrôle'
        : 'À surveiller dans votre frigo';
    final statusIcon = freshnessPercent >= 50
        ? Icons.check_circle
        : Icons.warning_amber_rounded;
    final progress = (freshnessPercent / 100).clamp(0.0, 1.0);
    final productSummary = productCount == 0
        ? 'Aucun produit enregistré'
        : '$productCount ${productCount == 1 ? 'produit' : 'produits'} enregistré${productCount == 1 ? '' : 's'}';

    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFFFFFF), Color(0xFFF0F7F1)],
        ),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: statusColor.withValues(alpha: 0.24)),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF173D23).withValues(alpha: 0.08),
            blurRadius: 24,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Stack(
        children: [
          Positioned(
            right: -52,
            top: 24,
            child: Container(
              width: 190,
              height: 190,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: statusColor.withValues(alpha: 0.045),
              ),
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(statusIcon, color: statusColor, size: 23),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'ÉTAT DU FRIGO',
                          style: TextStyle(
                            fontSize: 10,
                            letterSpacing: 1.3,
                            fontWeight: FontWeight.w800,
                            color: _neonMutedText,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          statusTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: statusColor,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          productSummary,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: _neonMutedText,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 22),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Fraîcheur globale',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: _neonText,
                          ),
                        ),
                        const SizedBox(height: 7),
                        const Text(
                          'Indice de fraîcheur de vos produits',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.4,
                            fontWeight: FontWeight.w500,
                            color: _neonMutedText,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            freshnessPercent >= 50
                                ? 'Bon niveau'
                                : 'À surveiller',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              color: statusColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 14),
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        SizedBox(
                          width: 124,
                          height: 124,
                          child: CircularProgressIndicator(
                            value: progress,
                            strokeWidth: 10,
                            strokeCap: StrokeCap.round,
                            backgroundColor: const Color(0xFFDDE7DF),
                            valueColor: AlwaysStoppedAnimation<Color>(
                              statusColor,
                            ),
                          ),
                        ),
                        Container(
                          width: 94,
                          height: 94,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.92),
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: statusColor.withValues(alpha: 0.1),
                                blurRadius: 12,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                '$freshnessPercent%',
                                style: TextStyle(
                                  fontSize: 25,
                                  height: 1,
                                  fontWeight: FontWeight.w900,
                                  color: statusColor,
                                ),
                              ),
                              const SizedBox(height: 5),
                              Text(
                                'FRAIS',
                                style: TextStyle(
                                  fontSize: 9,
                                  letterSpacing: 1.2,
                                  fontWeight: FontWeight.w800,
                                  color: statusColor.withValues(alpha: 0.75),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ProductCard extends StatelessWidget {
  final String name;
  final String subtitle;
  final String date;
  final int daysLeft;
  final int progress;
  final Color color;
  final String icon;
  final String? imagePath;
  final String? imageUrl;
  final String brand;
  final String category;
  final String expirationDate;
  final String addedDate;
  final VoidCallback? onTap;

  const _ProductCard({
    required this.name,
    required this.subtitle,
    required this.date,
    required this.daysLeft,
    required this.progress,
    required this.color,
    required this.icon,
    this.imagePath,
    this.imageUrl,
    required this.brand,
    required this.category,
    required this.expirationDate,
    required this.addedDate,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: _neonSurface,
          borderRadius: BorderRadius.circular(24),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 58,
              height: 58,
              decoration: BoxDecoration(
                color: const Color(0xFFF4F8F4),
                borderRadius: BorderRadius.circular(18),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: _productImageContent(
                  icon: icon,
                  size: 58,
                  imagePath: imagePath,
                  imageUrl: imageUrl,
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF18251C),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF66736A),
                    ),
                  ),
                  const SizedBox(height: 13),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: LinearProgressIndicator(
                      value: progress / 100,
                      minHeight: 8,
                      backgroundColor: const Color(0xFFDDE7DF),
                      valueColor: AlwaysStoppedAnimation<Color>(color),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            const Icon(Icons.chevron_right, color: _neonMutedText),
          ],
        ),
      ),
    );
  }
}

enum _ProductsSort { expirationDate, category }

class _ProductListEntry {
  final String name;
  final String brand;
  final String category;
  final String addedDate;
  final String expirationDate;
  final int daysLeft;
  final int progress;
  final String icon;
  final String? imagePath;
  final String? imageUrl;

  const _ProductListEntry({
    required this.name,
    required this.brand,
    required this.category,
    required this.addedDate,
    required this.expirationDate,
    required this.daysLeft,
    required this.progress,
    required this.icon,
    this.imagePath,
    this.imageUrl,
  });
}

class ProductsScreen extends StatefulWidget {
  final List<FridgeProduct> addedProducts;

  const ProductsScreen({super.key, this.addedProducts = const []});

  @override
  State<ProductsScreen> createState() => _ProductsScreenState();
}

class _ProductsScreenState extends State<ProductsScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  _ProductsSort _sort = _ProductsSort.expirationDate;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final products = <_ProductListEntry>[
      ...widget.addedProducts.map(
        (product) => _ProductListEntry(
          name: product.name,
          brand: product.brand,
          category: product.category,
          addedDate: product.addedDate,
          expirationDate: product.expirationDate,
          daysLeft: _daysLeft(product.expirationDate),
          progress: _progress(product.expirationDate),
          icon: _categoryIcon(product.category),
          imagePath: product.imagePath,
          imageUrl: product.imageUrl,
        ),
      ),
    ];
    final query = _searchQuery.trim().toLowerCase();
    final visibleProducts = products
        .where(
          (product) =>
              query.isEmpty ||
              product.name.toLowerCase().contains(query) ||
              product.category.toLowerCase().contains(query),
        )
        .toList();
    visibleProducts.sort((first, second) {
      if (_sort == _ProductsSort.category) {
        final categoryOrder = first.category.toLowerCase().compareTo(
          second.category.toLowerCase(),
        );
        if (categoryOrder != 0) return categoryOrder;
        return first.name.toLowerCase().compareTo(second.name.toLowerCase());
      }
      return first.daysLeft.compareTo(second.daysLeft);
    });

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 30, 22, 120),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Mes produits',
                  style: TextStyle(
                    fontSize: 34,
                    fontWeight: FontWeight.w800,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                PopupMenuButton<_ProductsSort>(
                  tooltip: 'Trier les produits',
                  initialValue: _sort,
                  onSelected: (sort) => setState(() => _sort = sort),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  itemBuilder: (context) => const [
                    PopupMenuItem(
                      value: _ProductsSort.expirationDate,
                      child: Text('Date d’expiration (la plus proche)'),
                    ),
                    PopupMenuItem(
                      value: _ProductsSort.category,
                      child: Text('Catégorie (A à Z)'),
                    ),
                  ],
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: _neonSurface,
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.05),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: const Icon(
                      Icons.tune_rounded,
                      color: Color(0xFF348A45),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 22),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: _neonSurface,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: const Color(0xFFDDE7DF)),
              ),
              child: TextField(
                controller: _searchController,
                onChanged: (value) => setState(() => _searchQuery = value),
                decoration: InputDecoration(
                  hintText: 'Rechercher un produit…',
                  hintStyle: const TextStyle(color: Color(0xFF66736A)),
                  icon: const Icon(Icons.search, color: Color(0xFF348A45)),
                  border: InputBorder.none,
                  suffixIcon: _searchQuery.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Effacer la recherche',
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _searchQuery = '');
                          },
                          icon: const Icon(Icons.close_rounded),
                        ),
                ),
              ),
            ),
            const SizedBox(height: 20),
            Expanded(
              child: visibleProducts.isEmpty
                  ? Center(
                      child: Text(
                        query.isEmpty
                            ? 'Aucun produit dans votre frigo.'
                            : 'Aucun produit trouvé.',
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: _neonMutedText,
                        ),
                      ),
                    )
                  : ListView.builder(
                      itemCount: visibleProducts.length,
                      itemBuilder: (context, index) {
                        final product = visibleProducts[index];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _ProductListRow(
                            name: product.name,
                            daysLeft: product.daysLeft,
                            progress: product.progress,
                            icon: product.icon,
                            imagePath: product.imagePath,
                            imageUrl: product.imageUrl,
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => ProductDetailsScreen(
                                  productName: product.name,
                                  photoIcon: product.icon,
                                  imagePath: product.imagePath,
                                  imageUrl: product.imageUrl,
                                  brand: product.brand,
                                  category: product.category,
                                  expirationDate: product.expirationDate,
                                  addedDate: product.addedDate,
                                  daysLeft: product.daysLeft,
                                  progressValue: product.progress / 100,
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  int _daysLeft(String expirationDate) {
    return _daysUntilExpiration(expirationDate);
  }

  int _progress(String expirationDate) {
    final days = _daysLeft(expirationDate);
    return (days * 5).clamp(0, 100);
  }

  String _categoryIcon(String category) {
    if (category.startsWith('🥛')) return '🥛';
    if (category.startsWith('🥩')) return '🥩';
    if (category.startsWith('🐟')) return '🐟';
    if (category.startsWith('🥚')) return '🥚';
    if (category.startsWith('🥬')) return '🥬';
    if (category.startsWith('🍞')) return '🍞';
    if (category.startsWith('🧀')) return '🧀';
    if (category.startsWith('🥤')) return '🥤';
    if (category.startsWith('🍅')) return '🍅';
    return '📦';
  }
}

class _ProductListRow extends StatelessWidget {
  final String name;
  final int daysLeft;
  final int progress;
  final String icon;
  final String? imagePath;
  final String? imageUrl;
  final VoidCallback? onTap;

  const _ProductListRow({
    required this.name,
    required this.daysLeft,
    required this.progress,
    required this.icon,
    this.imagePath,
    this.imageUrl,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _neonSurface,
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 13,
              offset: const Offset(0, 5),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 50,
              height: 50,
              decoration: BoxDecoration(
                color: const Color(0xFFF4F8F4),
                borderRadius: BorderRadius.circular(14),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: _productImageContent(
                  icon: icon,
                  size: 50,
                  imagePath: imagePath,
                  imageUrl: imageUrl,
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF18251C),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _expirationStatus(daysLeft),
                    style: TextStyle(
                      fontSize: 12,
                      color: daysLeft <= 0
                          ? const Color(0xFFD93434)
                          : const Color(0xFF66736A),
                      fontWeight: daysLeft <= 0
                          ? FontWeight.w700
                          : FontWeight.normal,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: LinearProgressIndicator(
                      value: progress / 100,
                      minHeight: 7,
                      backgroundColor: const Color(0xFFDDE7DF),
                      valueColor: AlwaysStoppedAnimation<Color>(
                        _riskColor(progress),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right, color: Color(0xFF66736A)),
          ],
        ),
      ),
    );
  }

  Color _riskColor(int progress) {
    if (progress >= 70) return const Color(0xFF348A45);
    if (progress >= 34) return const Color(0xFFFFD500);
    return const Color(0xFFFF3B81);
  }
}

class AddProductScreen extends StatefulWidget {
  final Future<ExpiryNotificationResult> Function(FridgeProduct)?
  onProductAdded;
  final bool isFirstProduct;

  const AddProductScreen({
    super.key,
    this.onProductAdded,
    this.isFirstProduct = false,
  });

  @override
  State<AddProductScreen> createState() => _AddProductScreenState();
}

class _AddProductScreenState extends State<AddProductScreen> {
  final List<String> productCategories = const [
    '🥛 Produits laitiers',
    '🥩 Viandes',
    '🐟 Poissons & fruits de mer',
    '🥚 Œufs',
    '🥬 Fruits & légumes',
    '🍞 Pain & boulangerie',
    '🧀 Fromages',
    '🥫 Épicerie',
    '🥤 Boissons',
    '🍱 Plats préparés & restes',
    '📦 Autre',
  ];

  late String selectedMode;
  String? selectedCategory;
  String _detectedBrand = '';
  String? _detectedImageUrl;
  bool _isScannedProduct = false;
  bool _isMinimalManualEntry = false;
  final TextEditingController productNameController = TextEditingController();
  final TextEditingController datePurchaseController = TextEditingController();
  final TextEditingController expirationController = TextEditingController();

  @override
  void initState() {
    super.initState();
    selectedMode = widget.isFirstProduct ? 'manual' : 'scanner';
    final today = DateTime.now();
    datePurchaseController.text = '${today.day}/${today.month}/${today.year}';
    expirationController.text = 'Sélectionner date d’expiration';
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(22, 24, 22, 120),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.isFirstProduct
                  ? 'Enregistrons ton premier produit'
                  : 'Ajouter un produit',
              style: TextStyle(
                fontSize: widget.isFirstProduct ? 30 : 34,
                fontWeight: FontWeight.w800,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
            if (widget.isFirstProduct) ...[
              const SizedBox(height: 8),
              const Text(
                'Il sera le premier aliment de ton frigo. Scanne-le ou ajoute-le manuellement.',
                style: TextStyle(
                  fontSize: 15,
                  height: 1.4,
                  color: _neonMutedText,
                ),
              ),
            ],
            const SizedBox(height: 24),
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 140,
                    child: _ModeSelectionTile(
                      title: 'Scanner',
                      icon: Icons.qr_code_scanner_rounded,
                      selected: false,
                      iconColor: Colors.white,
                      backgroundColor: const Color(0xFF348A45),
                      textColor: Colors.white,
                      onTap: _openScanner,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: SizedBox(
                    height: 140,
                    child: _ModeSelectionTile(
                      title: 'Ajouter manuellement',
                      icon: Icons.edit_note_rounded,
                      selected: selectedMode == 'manual',
                      iconColor: const Color(0xFF348A45),
                      backgroundColor: _neonSurface,
                      textColor: const Color(0xFF18251C),
                      onTap: () => setState(() {
                        selectedMode = 'manual';
                      }),
                    ),
                  ),
                ),
              ],
            ),
            if (selectedMode == 'manual') ...[
              const SizedBox(height: 24),
              _ManualProductForm(
                categories: productCategories,
                selectedCategory: selectedCategory,
                onCategoryChanged: (String? category) => setState(() {
                  selectedCategory = category;
                }),
                productNameController: productNameController,
                datePurchaseController: datePurchaseController,
                expirationController: expirationController,
                brand: _detectedBrand,
                imageUrl: _detectedImageUrl,
                isScannedProduct: _isScannedProduct,
                isMinimalManualEntry: _isMinimalManualEntry,
                onProductAdded:
                    widget.onProductAdded ??
                    (_) async => ExpiryNotificationResult.notNeeded,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _openScanner() async {
    final scanResult = await Navigator.of(context).push<_ScanResult>(
      MaterialPageRoute(builder: (_) => const _BarcodeScannerScreen()),
    );

    if (!mounted || scanResult == null) return;
    setState(() {
      selectedMode = 'manual';
      _isMinimalManualEntry = scanResult.isMinimalManualEntry;
      _isScannedProduct = scanResult.product != null;
    });
    final detectedProduct = scanResult.product;
    if (detectedProduct == null) {
      productNameController.clear();
      selectedCategory = '📦 Autre';
      _detectedBrand = '';
      _detectedImageUrl = null;
      expirationController.text = 'Sélectionner date d’expiration';
      return;
    }
    productNameController.text = detectedProduct.name;
    selectedCategory = detectedProduct.category;
    _detectedBrand = detectedProduct.brand;
    _detectedImageUrl = detectedProduct.imageUrl;
    final expirationDetected = detectedProduct.hasExpirationDate;
    expirationController.text = expirationDetected
        ? detectedProduct.expirationDate
        : 'Sélectionner date d’expiration';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          expirationDetected
              ? '${detectedProduct.name} ajouté à votre frigo.'
              : '${detectedProduct.name} détecté. Renseignez sa date d’expiration.',
        ),
      ),
    );
  }
}

class _DetectedProduct {
  final String name;
  final String brand;
  final String category;
  final String expirationDate;
  final String? imageUrl;

  const _DetectedProduct({
    required this.name,
    required this.brand,
    required this.category,
    required this.expirationDate,
    required this.imageUrl,
  });

  bool get hasExpirationDate =>
      expirationDate.isNotEmpty && expirationDate != 'À renseigner';
}

class _ScanResult {
  final _DetectedProduct? product;
  final bool isMinimalManualEntry;

  const _ScanResult.manual({this.isMinimalManualEntry = false})
    : product = null;
  const _ScanResult.product(this.product) : isMinimalManualEntry = false;
}

class _BarcodeScannerScreen extends StatefulWidget {
  const _BarcodeScannerScreen();

  @override
  State<_BarcodeScannerScreen> createState() => _BarcodeScannerScreenState();
}

class _BarcodeScannerScreenState extends State<_BarcodeScannerScreen> {
  bool _isProcessing = false;

  Future<void> _onBarcodeDetected(BarcodeCapture capture) async {
    if (_isProcessing || capture.barcodes.isEmpty) return;

    final code = capture.barcodes.first.rawValue?.trim();
    if (code == null || code.isEmpty) return;
    _isProcessing = true;
    late final _DetectedProduct? product;
    try {
      product = await _findProduct(code);
    } on _ProductLookupException catch (error) {
      if (!mounted) return;
      await _showLookupError(error.message);
      return;
    }
    if (!mounted) return;
    if (product == null) {
      _showManualFallback();
      return;
    }

    _showConfirmation(product);
  }

  Future<_DetectedProduct?> _findProduct(String code) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(
        Uri.parse(
          'https://world.openfoodfacts.org/api/v2/product/$code.json'
          '?fields=product_name,product_name_fr,brands,categories_tags,image_front_url,image_url',
        ),
      );
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(
        const Duration(seconds: 8),
      );
      if (response.statusCode != HttpStatus.ok) {
        throw _ProductLookupException(
          'Le catalogue Open Food Facts est indisponible (HTTP ${response.statusCode}).',
        );
      }

      final responseBody = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 8));
      final data = jsonDecode(responseBody);
      if (data is! Map<String, dynamic> || data['status'] != 1) return null;
      final productData = data['product'];
      if (productData is! Map<String, dynamic>) return null;

      final name =
          (productData['product_name_fr'] ??
                  productData['product_name'] ??
                  productData['brands'])
              ?.toString()
              .trim();
      if (name == null || name.isEmpty) return null;
      final brand = productData['brands']?.toString().trim() ?? '';
      final imageUrl =
          (productData['image_front_url'] ?? productData['image_url'])
              ?.toString()
              .trim();

      return _DetectedProduct(
        name: name,
        brand: brand,
        category: _categoryFrom(productData['categories_tags']),
        expirationDate: 'À renseigner',
        imageUrl:
            imageUrl != null &&
                (imageUrl.startsWith('https://') ||
                    imageUrl.startsWith('http://'))
            ? imageUrl
            : null,
      );
    } on _ProductLookupException {
      rethrow;
    } on Exception catch (error) {
      throw _ProductLookupException(
        'Impossible de contacter Open Food Facts : $error',
      );
    } finally {
      client.close(force: true);
    }
  }

  String _categoryFrom(Object? categories) {
    final text = categories is List ? categories.join(' ').toLowerCase() : '';
    if (text.contains('dairy') ||
        text.contains('lait') ||
        text.contains('yogurt') ||
        text.contains('yaourt')) {
      return '🥛 Produits laitiers';
    }
    if (text.contains('meat') || text.contains('viande')) return '🥩 Viandes';
    if (text.contains('fish') || text.contains('poisson')) {
      return '🐟 Poissons & fruits de mer';
    }
    if (text.contains('egg') || text.contains('œuf') || text.contains('oeuf')) {
      return '🥚 Œufs';
    }
    if (text.contains('fruit') ||
        text.contains('vegetable') ||
        text.contains('légume')) {
      return '🥬 Fruits & légumes';
    }
    if (text.contains('beverage') ||
        text.contains('drink') ||
        text.contains('boisson')) {
      return '🥤 Boissons';
    }
    return '📦 Autre';
  }

  Future<void> _showConfirmation(_DetectedProduct product) async {
    final expirationDetected = product.hasExpirationDate;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          expirationDetected ? 'Produit détecté' : 'Nom du produit détecté',
        ),
        content: Text(
          expirationDetected
              ? '${product.name}\nDate d’expiration : ${product.expirationDate}\n\nVérifiez les informations puis validez cet ajout.'
              : '${product.name}\n\nLa date d’expiration n’est pas indiquée sur le code-barres. Vous pourrez la renseigner dans le formulaire.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Modifier manuellement'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(expirationDetected ? 'Valider' : 'Renseigner la date'),
          ),
        ],
      ),
    );

    if (!mounted) return;
    if (confirmed == true) {
      Navigator.pop(context, _ScanResult.product(product));
    } else {
      Navigator.pop(context, const _ScanResult.manual());
    }
  }

  Future<void> _showManualFallback() async {
    final addManually = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Produit non reconnu'),
        content: const Text(
          'Ce code-barres n’est pas référencé. Vous pourrez saisir uniquement son nom et sa date d’expiration.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Réessayer'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Ajouter manuellement'),
          ),
        ],
      ),
    );

    if (!mounted) return;
    if (addManually == true) {
      Navigator.pop(
        context,
        const _ScanResult.manual(isMinimalManualEntry: true),
      );
    } else {
      setState(() => _isProcessing = false);
    }
  }

  Future<void> _showLookupError(String message) async {
    final addManually = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Recherche indisponible'),
        content: Text('$message Vous pouvez réessayer ou saisir le produit.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Réessayer'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Saisir le produit'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (addManually == true) {
      Navigator.pop(
        context,
        const _ScanResult.manual(isMinimalManualEntry: true),
      );
    } else {
      setState(() => _isProcessing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Scanner un produit')),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(onDetect: _onBarcodeDetected),
          Center(
            child: Container(
              width: 280,
              height: 150,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white, width: 3),
                borderRadius: BorderRadius.circular(18),
              ),
            ),
          ),
          const Positioned(
            left: 24,
            right: 24,
            bottom: 36,
            child: Text(
              'Placez le code-barres dans le cadre',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProductLookupException implements Exception {
  final String message;

  const _ProductLookupException(this.message);
}

class _ExpirationDateCameraScreen extends StatefulWidget {
  const _ExpirationDateCameraScreen();

  @override
  State<_ExpirationDateCameraScreen> createState() =>
      _ExpirationDateCameraScreenState();
}

class _ExpirationDateCameraScreenState
    extends State<_ExpirationDateCameraScreen>
    with WidgetsBindingObserver {
  camera.CameraController? _controller;
  String? _cameraError;
  bool _isInitializing = false;
  bool _isTakingPicture = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_initializeCamera());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    final controller = _controller;
    if (controller != null) unawaited(controller.dispose());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) {
      final controller = _controller;
      _controller = null;
      if (controller != null) {
        unawaited(controller.dispose());
        if (mounted) setState(() {});
      }
    } else if (state == AppLifecycleState.resumed &&
        _controller == null &&
        !_isInitializing) {
      unawaited(_initializeCamera());
    }
  }

  Future<void> _initializeCamera() async {
    if (_isInitializing) return;
    _isInitializing = true;
    try {
      final cameras = await camera.availableCameras();
      if (cameras.isEmpty) {
        if (mounted) {
          setState(() {
            _cameraError = 'Aucune caméra n’est disponible sur cet appareil.';
          });
        }
        return;
      }

      final rearCameras = cameras
          .where(
            (description) =>
                description.lensDirection == camera.CameraLensDirection.back,
          )
          .toList();
      final selectedCamera = rearCameras.isNotEmpty
          ? rearCameras.first
          : cameras.first;
      final controller = camera.CameraController(
        selectedCamera,
        camera.ResolutionPreset.high,
        enableAudio: false,
      );
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() {
        _controller = controller;
        _cameraError = null;
      });
    } on camera.CameraException catch (error) {
      if (mounted) {
        setState(() {
          _cameraError = error.description ?? error.code;
        });
      }
    } finally {
      _isInitializing = false;
    }
  }

  Future<void> _takePicture() async {
    final controller = _controller;
    if (controller == null || _isTakingPicture) return;

    setState(() => _isTakingPicture = true);
    try {
      final image = await controller.takePicture();
      if (mounted) Navigator.of(context).pop<XFile>(image);
    } on camera.CameraException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Impossible de prendre la photo : ${error.description ?? error.code}',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _isTakingPicture = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final cameraReady = controller != null && controller.value.isInitialized;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Photographier la date'),
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
      ),
      body: cameraReady
          ? Stack(
              fit: StackFit.expand,
              children: [
                Center(child: camera.CameraPreview(controller)),
                Positioned(
                  left: 20,
                  right: 20,
                  top: 20,
                  child: Text(
                    'Place la date dans le cadre, puis prends la photo.',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      shadows: const [
                        Shadow(blurRadius: 8, color: Colors.black),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 28,
                  child: Center(
                    child: FilledButton.icon(
                      onPressed: _isTakingPicture ? null : _takePicture,
                      icon: _isTakingPicture
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.camera_alt_rounded),
                      label: Text(
                        _isTakingPicture ? 'Capture…' : 'Prendre la photo',
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF348A45),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 16,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            )
          : Center(
              child: _cameraError == null
                  ? const CircularProgressIndicator(color: Colors.white)
                  : Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.no_photography_outlined,
                            color: Colors.white,
                            size: 44,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'La caméra ne peut pas être ouverte : $_cameraError',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white),
                          ),
                          const SizedBox(height: 20),
                          OutlinedButton(
                            onPressed: _initializeCamera,
                            child: const Text('Réessayer'),
                          ),
                        ],
                      ),
                    ),
            ),
    );
  }
}

class _ModeSelectionTile extends StatelessWidget {
  final String title;
  final IconData icon;
  final bool selected;
  final Color iconColor;
  final Color backgroundColor;
  final Color textColor;
  final VoidCallback onTap;

  const _ModeSelectionTile({
    required this.title,
    required this.icon,
    required this.selected,
    required this.iconColor,
    required this.backgroundColor,
    required this.textColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        padding: const EdgeInsets.all(14),
        constraints: const BoxConstraints(minHeight: 118),
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: selected ? const Color(0xFF348A45) : const Color(0xFFDDE7DF),
            width: selected ? 2 : 1,
          ),
          boxShadow: selected
              ? [
                  BoxShadow(
                    color: const Color(0xFF348A45).withValues(alpha: 0.18),
                    blurRadius: 14,
                    offset: const Offset(0, 8),
                  ),
                ]
              : null,
        ),
        child: Column(
          children: [
            Icon(icon, color: iconColor, size: 40),
            const SizedBox(height: 8),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 17,
                color: textColor,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScannerPanel extends StatefulWidget {
  final bool productDetected;

  const _ScannerPanel({required this.productDetected});

  @override
  State<_ScannerPanel> createState() => _ScannerPanelState();
}

class _ScannerPanelState extends State<_ScannerPanel> {
  final ImagePicker _picker = ImagePicker();
  XFile? _image;
  final TextEditingController _expirationController = TextEditingController(
    text: '18 septembre 2026',
  );
  bool expirationAutoDetected = true;

  Future<void> _openCamera() async {
    try {
      final XFile? image = await _picker.pickImage(source: ImageSource.camera);
      if (!mounted) return;
      if (image != null) {
        setState(() {
          _image = image;
        });
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Impossible d’accéder à l’appareil photo.'),
        ),
      );
    }
  }

  Future<void> _pickExpirationDate(BuildContext context) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.now(),
      firstDate: DateTime(2024),
      lastDate: DateTime(2100),
      helpText: 'Ajouter la date d’expiration',
    );

    if (picked != null) {
      setState(() {
        expirationAutoDetected = false;
        _expirationController.text =
            '${picked.day}/${picked.month}/${picked.year}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: const [
            Icon(
              Icons.qr_code_scanner_rounded,
              color: Color(0xFF348A45),
              size: 48,
            ),
            SizedBox(width: 12),
            Expanded(
              child: Text(
                'Scannez le code-barres de votre produit',
                style: TextStyle(
                  fontSize: 15,
                  color: Color(0xFF66736A),
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (widget.productDetected)
          const Text(
            'Produit détecté',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: Color(0xFF18251C),
            ),
          ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFFF4F8F4),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: const Color(0xFFF4F8F4),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: _image == null
                    ? const Center(
                        child: Text('🥛', style: TextStyle(fontSize: 34)),
                      )
                    : ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: kIsWeb
                            ? Image.network(
                                _image!.path,
                                fit: BoxFit.cover,
                                width: 72,
                                height: 72,
                              )
                            : Image.file(
                                File(_image!.path),
                                fit: BoxFit.cover,
                                width: 72,
                                height: 72,
                              ),
                      ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: const [
                    Text(
                      'Lait demi-écrémé',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF18251C),
                      ),
                    ),
                    SizedBox(height: 6),
                    Text(
                      'Classé dans la catégorie : Produits laitiers',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF66736A),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (expirationAutoDetected)
          const Text(
            'Date d’expiration détectée',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: Color(0xFF18251C),
            ),
          )
        else
          const Text(
            'Date d’expiration non détectée',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: Color(0xFFFFC2A6),
            ),
          ),
        const SizedBox(height: 10),
        GestureDetector(
          onTap: () => _pickExpirationDate(context),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: const Color(0xFFF4F8F4),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFDDE7DF)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _expirationController.text,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF18251C),
                    ),
                  ),
                ),
                const Icon(Icons.calendar_today, color: Color(0xFF348A45)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: expirationAutoDetected
                ? () {}
                : () => _pickExpirationDate(context),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF348A45),
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
              ),
            ),
            child: Text(
              expirationAutoDetected
                  ? 'Ajouter au frigo'
                  : 'Ajouter la date d’expiration',
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        GestureDetector(
          onTap: _openCamera,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: const Color(0xFFF4F8F4),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: const [
                Icon(Icons.camera_alt_rounded, color: Color(0xFF348A45)),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Accès appareil photo pour scanner le code-barres',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF18251C),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ManualProductForm extends StatefulWidget {
  final List<String> categories;
  final String? selectedCategory;
  final ValueChanged<String?> onCategoryChanged;
  final TextEditingController productNameController;
  final TextEditingController datePurchaseController;
  final TextEditingController expirationController;
  final String brand;
  final String? imageUrl;
  final bool isScannedProduct;
  final bool isMinimalManualEntry;
  final Future<ExpiryNotificationResult> Function(FridgeProduct) onProductAdded;

  const _ManualProductForm({
    required this.categories,
    required this.selectedCategory,
    required this.onCategoryChanged,
    required this.productNameController,
    required this.datePurchaseController,
    required this.expirationController,
    required this.brand,
    required this.imageUrl,
    required this.isScannedProduct,
    required this.isMinimalManualEntry,
    required this.onProductAdded,
  });

  @override
  State<_ManualProductForm> createState() => _ManualProductFormState();
}

class _ManualProductFormState extends State<_ManualProductForm> {
  final ImagePicker _imagePicker = ImagePicker();
  XFile? _productImage;
  bool _isRecognizingExpiration = false;

  Future<void> _pickExpirationDate(
    BuildContext context,
    TextEditingController controller,
  ) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.now(),
      firstDate: DateTime(2024),
      lastDate: DateTime(2100),
      helpText: 'Choisir la date d’expiration',
    );

    if (picked != null) {
      controller.text = '${picked.day}/${picked.month}/${picked.year}';
    }
  }

  Future<void> _scanExpirationDate() async {
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'La lecture de date par caméra est disponible sur mobile.',
          ),
        ),
      );
      return;
    }
    if (_isRecognizingExpiration) return;

    setState(() => _isRecognizingExpiration = true);
    try {
      final image = await Navigator.of(context).push<XFile>(
        MaterialPageRoute(builder: (_) => const _ExpirationDateCameraScreen()),
      );
      if (image != null) await _recognizeExpirationImage(image);
    } on Exception catch (error) {
      if (!mounted) return;
      _showExpirationScanError(error);
    } finally {
      if (mounted) setState(() => _isRecognizingExpiration = false);
    }
  }

  Future<void> _recognizeExpirationImage(XFile image) async {
    if (!mounted) return;
    if (!_isRecognizingExpiration) {
      setState(() => _isRecognizingExpiration = true);
    }

    try {
      final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
      late final String recognizedText;
      try {
        final result = await recognizer.processImage(
          InputImage.fromFilePath(image.path),
        );
        recognizedText = result.text;
      } finally {
        await recognizer.close();
      }

      final candidates = extractExpirationDateCandidates(recognizedText);
      if (!mounted) return;
      if (candidates.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Aucune date lisible détectée. Tu peux la saisir avec le calendrier.',
            ),
          ),
        );
        return;
      }

      final selectedDate = await showDialog<DateTime>(
        context: context,
        builder: (context) {
          DateTime? selection = candidates.first;
          return StatefulBuilder(
            builder: (context, setDialogState) => AlertDialog(
              title: const Text('Vérifie la date détectée'),
              content: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 360),
                child: SingleChildScrollView(
                  child: RadioGroup<DateTime>(
                    groupValue: selection,
                    onChanged: (value) {
                      if (value != null) {
                        setDialogState(() => selection = value);
                      }
                    },
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          candidates.length == 1
                              ? 'Confirme la date lue sur l’emballage.'
                              : 'Plusieurs dates ont été repérées. Choisis la date d’expiration.',
                        ),
                        const SizedBox(height: 8),
                        ...candidates.map(
                          (date) => RadioListTile<DateTime>(
                            contentPadding: EdgeInsets.zero,
                            title: Text(_formatScannedDate(date)),
                            value: date,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Annuler'),
                ),
                FilledButton(
                  onPressed: selection == null
                      ? null
                      : () => Navigator.pop(context, selection),
                  child: const Text('Confirmer la date'),
                ),
              ],
            ),
          );
        },
      );

      if (selectedDate != null && mounted) {
        widget.expirationController.text = _formatScannedDate(selectedDate);
      }
    } on Exception catch (error) {
      if (!mounted) return;
      _showExpirationScanError(error);
    } finally {
      if (mounted) setState(() => _isRecognizingExpiration = false);
    }
  }

  void _showExpirationScanError(Object error) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Impossible de lire la date : $error. Tu peux la saisir avec le calendrier.',
        ),
      ),
    );
  }

  String _formatScannedDate(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';

  Future<void> _takeProductPhoto() async {
    try {
      final image = await _imagePicker.pickImage(source: ImageSource.camera);
      if (mounted && image != null) {
        setState(() => _productImage = image);
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Impossible d’accéder à l’appareil photo.'),
        ),
      );
    }
  }

  Future<void> _addProduct() async {
    final name = widget.productNameController.text.trim();
    final expirationDate = widget.expirationController.text.trim();
    if (name.isEmpty ||
        widget.selectedCategory == null ||
        expirationDate.isEmpty ||
        expirationDate == 'Sélectionner date d’expiration') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Renseignez le nom, la catégorie et la date d’expiration.',
          ),
        ),
      );
      return;
    }

    final product = FridgeProduct(
      notificationId: DateTime.now().microsecondsSinceEpoch & 0x7fffffff,
      name: name,
      brand: widget.brand,
      category: widget.selectedCategory!,
      addedDate: widget.datePurchaseController.text.trim(),
      expirationDate: expirationDate,
      imagePath: _productImage?.path,
      imageUrl: widget.imageUrl,
    );
    try {
      final notificationResult = await widget.onProductAdded(product);
      if (!mounted) return;
      final message = switch (notificationResult) {
        ExpiryNotificationResult.scheduled =>
          '$name a été ajouté. Un rappel d’expiration a été programmé.',
        ExpiryNotificationResult.permissionDenied =>
          '$name a été ajouté. Autorisez les notifications pour recevoir les rappels.',
        ExpiryNotificationResult.notNeeded =>
          '$name a été ajouté à votre frigo.',
      };
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } on _ProductPersistenceException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Le produit n’a pas pu être enregistré sur cet appareil. Réessayez.',
          ),
        ),
      );
    } on PlatformException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Produit ajouté, mais le rappel n’a pas pu être programmé : ${error.message ?? error.code}',
          ),
        ),
      );
    } on MissingPluginException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Produit ajouté, mais les notifications sont indisponibles : ${error.message}',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: _neonSurface,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: const Color(0xFFDDE7DF)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Ajout manuel',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: Color(0xFF18251C),
            ),
          ),
          const SizedBox(height: 14),
          if (widget.isScannedProduct) ...[
            Row(
              children: [
                if (widget.imageUrl != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: _productImageContent(
                      icon: '📦',
                      size: 64,
                      imageUrl: widget.imageUrl,
                    ),
                  ),
                if (widget.imageUrl != null) const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (widget.brand.isNotEmpty)
                        Text(
                          'Marque : ${widget.brand}',
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF66736A),
                          ),
                        ),
                      Text(
                        'Catégorie : ${widget.selectedCategory ?? '📦 Autre'}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF66736A),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
          ] else if (!widget.isMinimalManualEntry) ...[
            DropdownButtonFormField<String>(
              initialValue: widget.selectedCategory,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Catégorie',
                labelStyle: TextStyle(color: Color(0xFF66736A)),
                filled: true,
                fillColor: Color(0xFFF4F8F4),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(16)),
                ),
              ),
              items: widget.categories
                  .map(
                    (c) => DropdownMenuItem<String>(
                      value: c,
                      child: Text(
                        c,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  )
                  .toList(),
              onChanged: widget.onCategoryChanged,
            ),
            const SizedBox(height: 14),
          ],
          TextFormField(
            controller: widget.productNameController,
            readOnly: widget.isScannedProduct,
            decoration: const InputDecoration(
              labelText: 'Nom du produit',
              labelStyle: TextStyle(color: Color(0xFF66736A)),
              filled: true,
              fillColor: Color(0xFFF4F8F4),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.all(Radius.circular(16)),
              ),
            ),
          ),
          const SizedBox(height: 14),
          if (!widget.isScannedProduct && !widget.isMinimalManualEntry) ...[
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: widget.datePurchaseController,
                    readOnly: true,
                    decoration: const InputDecoration(
                      labelText: 'Date d’ajout',
                      labelStyle: TextStyle(color: Color(0xFF66736A)),
                      filled: true,
                      fillColor: Color(0xFFF4F8F4),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.all(Radius.circular(16)),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF348A45),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: const Icon(
                    Icons.calendar_today,
                    color: _neonBackground,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
          ],
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  controller: widget.expirationController,
                  readOnly: true,
                  onTap: () =>
                      _pickExpirationDate(context, widget.expirationController),
                  decoration: const InputDecoration(
                    labelText: 'Date d’expiration',
                    labelStyle: TextStyle(color: Color(0xFF66736A)),
                    filled: true,
                    fillColor: Color(0xFFF4F8F4),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.all(Radius.circular(16)),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF348A45),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const Icon(Icons.event, color: _neonBackground),
              ),
            ],
          ),
          if (!widget.isMinimalManualEntry) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _isRecognizingExpiration ? null : _scanExpirationDate,
              icon: _isRecognizingExpiration
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.document_scanner_outlined),
              label: Text(
                _isRecognizingExpiration
                    ? 'Lecture de la date…'
                    : 'Scanner la date avec la caméra',
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFF348A45),
                minimumSize: const Size(double.infinity, 48),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
          ],
          if (!widget.isMinimalManualEntry && !widget.isScannedProduct) ...[
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: _takeProductPhoto,
              icon: Icon(
                _productImage == null
                    ? Icons.camera_alt_outlined
                    : Icons.check_circle_outline,
              ),
              label: Text(
                _productImage == null
                    ? 'Ajouter une photo (optionnel)'
                    : 'Photo ajoutée',
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFF348A45),
                minimumSize: const Size(double.infinity, 48),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _addProduct,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF348A45),
                padding: const EdgeInsets.symmetric(vertical: 18),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
              child: const Text(
                'Ajouter au frigo',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: _neonBackground,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

List<String> _recipeIdeasFor(String category, String productName) {
  final normalizedCategory = category.toLowerCase();
  if (normalizedCategory.contains('viande')) {
    return [
      'Poêlée maison avec $productName et légumes de saison',
      'Boulettes de $productName aux herbes',
    ];
  }
  if (normalizedCategory.contains('poisson')) {
    return [
      '$productName au four avec citron et herbes',
      'Bowl de riz et $productName',
    ];
  }
  if (normalizedCategory.contains('légume') ||
      normalizedCategory.contains('fruit')) {
    return [
      'Salade fraîche autour de $productName',
      'Poêlée colorée avec $productName',
    ];
  }
  if (normalizedCategory.contains('lait') ||
      normalizedCategory.contains('fromage')) {
    return [
      'Gratin fondant avec $productName',
      'Omelette gourmande au $productName',
    ];
  }
  if (normalizedCategory.contains('œuf')) {
    return [
      'Omelette garnie avec $productName',
      'Œufs cocotte au $productName',
    ];
  }
  return [
    'Tartines gourmandes avec $productName',
    'Assiette composée autour de $productName',
  ];
}

class _ExpiryGuidanceCard extends StatelessWidget {
  final int daysLeft;

  const _ExpiryGuidanceCard({required this.daysLeft});

  @override
  Widget build(BuildContext context) {
    final status = daysLeft == 0
        ? 'Date de péremption atteinte aujourd’hui.'
        : 'Date de péremption dépassée depuis ${daysLeft.abs()} jour${daysLeft.abs() == 1 ? '' : 's'}.';

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: const Color(0xFFF4D3AE)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.info_outline_rounded, color: Color(0xFFB45309)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Que faire ?',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: const Color(0xFF713F12),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '$status La démarche dépend du type de date indiqué sur l’emballage :',
            style: const TextStyle(
              fontSize: 13,
              height: 1.45,
              fontWeight: FontWeight.w600,
              color: Color(0xFF713F12),
            ),
          ),
          const SizedBox(height: 14),
          const _ExpiryGuidanceSection(
            title: 'DLC — « À consommer jusqu’au… »',
            description:
                'Limite impérative de sécurité pour les aliments périssables. Si la date est dépassée, ne consommez pas le produit, même s’il semble normal. Jetez-le ou compostez-le si cela convient.',
          ),
          const SizedBox(height: 12),
          const _ExpiryGuidanceSection(
            title: 'DDM — « À consommer de préférence avant… »',
            description:
                'Date de qualité, fréquente pour les produits secs, conserves, surgelés et lait UHT. Le produit peut rester consommable après cette date s’il a été bien conservé et si l’emballage est intact. Vérifiez son aspect et son odeur ; en cas de doute ou d’altération, ne le consommez pas. Ces vérifications ne garantissent pas à elles seules l’innocuité.',
          ),
        ],
      ),
    );
  }
}

class _ExpiryGuidanceSection extends StatelessWidget {
  final String title;
  final String description;

  const _ExpiryGuidanceSection({
    required this.title,
    required this.description,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w800,
            color: Color(0xFF18251C),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          description,
          style: const TextStyle(
            fontSize: 12,
            height: 1.45,
            color: Color(0xFF4B5563),
          ),
        ),
      ],
    );
  }
}

class ProductDetailsScreen extends StatelessWidget {
  final String productName;
  final String photoIcon;
  final String? imagePath;
  final String? imageUrl;
  final String brand;
  final String category;
  final String expirationDate;
  final String addedDate;
  final int daysLeft;
  final double progressValue;

  const ProductDetailsScreen({
    super.key,
    required this.productName,
    required this.photoIcon,
    this.imagePath,
    this.imageUrl,
    required this.brand,
    required this.category,
    required this.expirationDate,
    required this.addedDate,
    required this.daysLeft,
    required this.progressValue,
  });

  Color _statusTextColor(int daysLeft) {
    if (daysLeft <= 0) return const Color(0xFFFF3B81);
    return const Color(0xFF18251C);
  }

  Color _statusBarColor(int daysLeft) {
    if (daysLeft <= 0) {
      return const Color(0xFFFF3B81);
    }
    if (daysLeft < 5) {
      return const Color(0xFFFF8A3D);
    }
    if (daysLeft <= 12) {
      return const Color(0xFFFFD500);
    }
    if (daysLeft > 15) {
      return const Color(0xFF348A45);
    }
    return const Color(0xFFFFD500);
  }

  @override
  Widget build(BuildContext context) {
    final recipeIdeas = _recipeIdeasFor(category, productName);
    return Scaffold(
      backgroundColor: const Color(0xFFFFFFFF),
      appBar: AppBar(
        backgroundColor: const Color(0xFFFFFFFF),
        elevation: 0,
        automaticallyImplyLeading: false,
        titleSpacing: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(
            Icons.arrow_back_ios_new_rounded,
            color: Color(0xFF18251C),
          ),
        ),
        title: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: const Color(0xFFF4F8F4),
                borderRadius: BorderRadius.circular(16),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: _productImageContent(
                  icon: photoIcon,
                  size: 46,
                  imagePath: imagePath,
                  imageUrl: imageUrl,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    productName,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF18251C),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  if (brand.isNotEmpty)
                    Text(
                      'Marque : $brand',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF66736A),
                      ),
                    ),
                  Text(
                    'Catégorie : $category',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF66736A),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            onPressed: () {},
            icon: const Icon(
              Icons.more_horiz_rounded,
              color: Color(0xFF18251C),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 120),
          children: [
            Container(
              height: 180,
              decoration: BoxDecoration(
                color: const Color(0xFFF4F8F4),
                borderRadius: BorderRadius.circular(30),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.05),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(30),
                child: _productImageContent(
                  icon: photoIcon,
                  size: 150,
                  width: double.infinity,
                  height: 180,
                  imagePath: imagePath,
                  imageUrl: imageUrl,
                ),
              ),
            ),
            const SizedBox(height: 20),
            Text(
              productName,
              style: const TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w800,
                color: Color(0xFF18251C),
              ),
            ),
            const SizedBox(height: 8),
            if (brand.isNotEmpty)
              Text(
                'Marque : $brand',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF66736A),
                ),
              ),
            Text(
              'Catégorie : $category',
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: Color(0xFF66736A),
              ),
            ),
            const SizedBox(height: 26),
            Row(
              children: [
                Expanded(
                  child: _DetailCard(
                    label: 'Date d’expiration',
                    value: expirationDate,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _DetailCard(label: 'Ajouté le', value: addedDate),
                ),
              ],
            ),
            const SizedBox(height: 22),
            const Text(
              'Temps restant',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: Color(0xFF18251C),
              ),
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              decoration: BoxDecoration(
                color: const Color(0xFFF4F8F4),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: const Color(0xFFDDE7DF), width: 1.5),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _expirationStatus(daysLeft),
                    style: TextStyle(
                      fontSize: daysLeft <= 0 ? 20 : 54,
                      fontWeight: FontWeight.w800,
                      color: _statusTextColor(daysLeft),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF4F8F4),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: const Color(0xFFDDE7DF),
                        width: 1,
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: LinearProgressIndicator(
                        value: daysLeft <= 0 ? 1 : progressValue,
                        minHeight: 12,
                        backgroundColor: const Color(0xFFDDE7DF),
                        valueColor: AlwaysStoppedAnimation<Color>(
                          _statusBarColor(daysLeft),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            const Text(
              'Idées de recettes',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: Color(0xFF18251C),
              ),
            ),
            const SizedBox(height: 12),
            ...recipeIdeas.map(
              (idea) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF4F8F4),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Row(
                    children: [
                      const Text('🍽️', style: TextStyle(fontSize: 22)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          idea,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF18251C),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (daysLeft <= 0) ...[
              const SizedBox(height: 22),
              _ExpiryGuidanceCard(daysLeft: daysLeft),
            ],
          ],
        ),
      ),
    );
  }
}

class _DetailCard extends StatelessWidget {
  final String label;
  final String value;

  const _DetailCard({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _neonSurface,
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 8,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              color: Color(0xFF66736A),
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            value,
            style: const TextStyle(
              fontSize: 16,
              color: Color(0xFF18251C),
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

class AlertsScreen extends StatelessWidget {
  final List<FridgeProduct> expiringProducts;

  const AlertsScreen({super.key, this.expiringProducts = const []});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 30, 22, 120),
        child: ListView(
          children: [
            Text(
              'Alertes',
              style: TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w800,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
            const SizedBox(height: 24),
            if (expiringProducts.isEmpty)
              const _AlertCard(
                title: 'Aucune alerte',
                subtitle: 'Aucun produit ne périme dans moins de 5 jours.',
                color: Color(0xFF348A45),
                icon: Icons.check_circle_outline,
              )
            else
              ...expiringProducts.map((product) {
                final daysUntilExpiration = _daysUntilExpiration(
                  product.expirationDate,
                );
                return Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: _AlertCard(
                    title: product.name,
                    subtitle: daysUntilExpiration == 0
                        ? 'Expire aujourd’hui'
                        : 'Expire dans $daysUntilExpiration jour${daysUntilExpiration == 1 ? '' : 's'}',
                    color: daysUntilExpiration <= 1
                        ? const Color(0xFFD93434)
                        : const Color(0xFFE98222),
                    icon: Icons.warning_amber_rounded,
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}

class _AlertCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final Color color;
  final IconData icon;

  const _AlertCard({
    required this.title,
    required this.subtitle,
    required this.color,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 16),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF18251C),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 13,
                    color: Color(0xFF66736A),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RecipeData {
  final String title;
  final String time;
  final String detail;
  final String icon;
  String get preparation =>
      _recipePreparations[title] ??
      (throw StateError('Preparation missing for $title.'));

  const _RecipeData({
    required this.title,
    required this.time,
    required this.detail,
    required this.icon,
  });
}

const List<_RecipeData> _recipes = [
  _RecipeData(
    title: 'Gratin de pâtes au fromage',
    time: '25 min',
    detail: 'Pâtes • Fromage • Crème',
    icon: '🍝',
  ),
  _RecipeData(
    title: 'Salade composée',
    time: '15 min',
    detail: 'Laitue • Tomates • Fromage',
    icon: '🥗',
  ),
  _RecipeData(
    title: 'Ratatouille provençale',
    time: '45 min',
    detail: 'Aubergine • Courgette • Tomate',
    icon: '🍲',
  ),
  _RecipeData(
    title: 'Quiche lorraine',
    time: '50 min',
    detail: 'Lardons • Œufs • Crème',
    icon: '🥧',
  ),
  _RecipeData(
    title: 'Lasagnes bolognaises',
    time: '1 h 10',
    detail: 'Pâtes • Bœuf • Tomate',
    icon: '🍝',
  ),
  _RecipeData(
    title: 'Risotto aux champignons',
    time: '35 min',
    detail: 'Riz • Champignons • Parmesan',
    icon: '🍚',
  ),
  _RecipeData(
    title: 'Curry de pois chiches',
    time: '30 min',
    detail: 'Pois chiches • Coco • Épices',
    icon: '🍛',
  ),
  _RecipeData(
    title: 'Soupe de légumes maison',
    time: '40 min',
    detail: 'Carotte • Poireau • Pomme de terre',
    icon: '🥣',
  ),
  _RecipeData(
    title: 'Omelette aux fines herbes',
    time: '12 min',
    detail: 'Œufs • Persil • Ciboulette',
    icon: '🍳',
  ),
  _RecipeData(
    title: 'Tarte aux tomates et moutarde',
    time: '40 min',
    detail: 'Tomates • Moutarde • Pâte brisée',
    icon: '🥧',
  ),
  _RecipeData(
    title: 'Poulet rôti au citron',
    time: '1 h',
    detail: 'Poulet • Citron • Thym',
    icon: '🍗',
  ),
  _RecipeData(
    title: 'Bœuf bourguignon',
    time: '2 h 30',
    detail: 'Bœuf • Carottes • Vin rouge',
    icon: '🥘',
  ),
  _RecipeData(
    title: 'Chili sin carne',
    time: '35 min',
    detail: 'Haricots rouges • Maïs • Tomate',
    icon: '🌶️',
  ),
  _RecipeData(
    title: 'Couscous aux légumes',
    time: '55 min',
    detail: 'Semoule • Légumes • Pois chiches',
    icon: '🍲',
  ),
  _RecipeData(
    title: 'Tajine de poulet aux olives',
    time: '1 h 15',
    detail: 'Poulet • Olives • Citron confit',
    icon: '🍗',
  ),
  _RecipeData(
    title: 'Brandade de morue',
    time: '50 min',
    detail: 'Morue • Pomme de terre • Ail',
    icon: '🐟',
  ),
  _RecipeData(
    title: 'Saumon en papillote',
    time: '25 min',
    detail: 'Saumon • Citron • Légumes',
    icon: '🐟',
  ),
  _RecipeData(
    title: 'Cabillaud à la provençale',
    time: '30 min',
    detail: 'Cabillaud • Tomates • Olives',
    icon: '🐟',
  ),
  _RecipeData(
    title: 'Gratin dauphinois',
    time: '1 h 20',
    detail: 'Pommes de terre • Crème • Ail',
    icon: '🥔',
  ),
  _RecipeData(
    title: 'Hachis parmentier',
    time: '55 min',
    detail: 'Bœuf • Purée • Oignon',
    icon: '🥘',
  ),
  _RecipeData(
    title: 'Croque-monsieur gratiné',
    time: '15 min',
    detail: 'Pain • Jambon • Emmental',
    icon: '🥪',
  ),
  _RecipeData(
    title: 'Tartiflette savoyarde',
    time: '1 h',
    detail: 'Pommes de terre • Reblochon • Oignon',
    icon: '🧀',
  ),
  _RecipeData(
    title: 'Pâtes carbonara',
    time: '20 min',
    detail: 'Pâtes • Lardons • Parmesan',
    icon: '🍝',
  ),
  _RecipeData(
    title: 'Pâtes au pesto de basilic',
    time: '20 min',
    detail: 'Pâtes • Basilic • Pignons',
    icon: '🍝',
  ),
  _RecipeData(
    title: 'Penne à l’arrabbiata',
    time: '25 min',
    detail: 'Penne • Tomate • Piment',
    icon: '🍝',
  ),
  _RecipeData(
    title: 'Nouilles sautées aux légumes',
    time: '25 min',
    detail: 'Nouilles • Chou • Carotte',
    icon: '🍜',
  ),
  _RecipeData(
    title: 'Pad thaï aux crevettes',
    time: '35 min',
    detail: 'Nouilles de riz • Crevettes • Cacahuètes',
    icon: '🍜',
  ),
  _RecipeData(
    title: 'Riz cantonais maison',
    time: '25 min',
    detail: 'Riz • Œufs • Petits pois',
    icon: '🍚',
  ),
  _RecipeData(
    title: 'Paella aux fruits de mer',
    time: '1 h',
    detail: 'Riz • Moules • Crevettes',
    icon: '🥘',
  ),
  _RecipeData(
    title: 'Bowl de quinoa et avocat',
    time: '20 min',
    detail: 'Quinoa • Avocat • Pois chiches',
    icon: '🥑',
  ),
  _RecipeData(
    title: 'Salade grecque',
    time: '15 min',
    detail: 'Concombre • Feta • Olives',
    icon: '🥗',
  ),
  _RecipeData(
    title: 'Salade niçoise',
    time: '25 min',
    detail: 'Thon • Œufs • Haricots verts',
    icon: '🥗',
  ),
  _RecipeData(
    title: 'Salade de lentilles',
    time: '30 min',
    detail: 'Lentilles • Carotte • Échalote',
    icon: '🥗',
  ),
  _RecipeData(
    title: 'Taboulé libanais',
    time: '25 min',
    detail: 'Boulgour • Persil • Menthe',
    icon: '🥗',
  ),
  _RecipeData(
    title: 'Salade César au poulet',
    time: '25 min',
    detail: 'Poulet • Laitue • Croûtons',
    icon: '🥗',
  ),
  _RecipeData(
    title: 'Gaspacho andalou',
    time: '15 min',
    detail: 'Tomate • Poivron • Concombre',
    icon: '🥣',
  ),
  _RecipeData(
    title: 'Velouté de potimarron',
    time: '40 min',
    detail: 'Potimarron • Crème • Muscade',
    icon: '🥣',
  ),
  _RecipeData(
    title: 'Soupe à l’oignon gratinée',
    time: '1 h',
    detail: 'Oignons • Bouillon • Comté',
    icon: '🥣',
  ),
  _RecipeData(
    title: 'Minestrone italien',
    time: '50 min',
    detail: 'Haricots • Pâtes • Légumes',
    icon: '🥣',
  ),
  _RecipeData(
    title: 'Velouté de petits pois',
    time: '25 min',
    detail: 'Petits pois • Menthe • Crème',
    icon: '🥣',
  ),
  _RecipeData(
    title: 'Galettes de sarrasin complètes',
    time: '30 min',
    detail: 'Sarrasin • Jambon • Œuf',
    icon: '🥞',
  ),
  _RecipeData(
    title: 'Crêpes aux champignons',
    time: '35 min',
    detail: 'Crêpes • Champignons • Fromage',
    icon: '🥞',
  ),
  _RecipeData(
    title: 'Frittata aux légumes',
    time: '30 min',
    detail: 'Œufs • Courgette • Poivron',
    icon: '🍳',
  ),
  _RecipeData(
    title: 'Œufs cocotte aux épinards',
    time: '20 min',
    detail: 'Œufs • Épinards • Crème',
    icon: '🍳',
  ),
  _RecipeData(
    title: 'Shakshuka aux poivrons',
    time: '30 min',
    detail: 'Œufs • Tomates • Poivrons',
    icon: '🍳',
  ),
  _RecipeData(
    title: 'Aubergines farcies',
    time: '50 min',
    detail: 'Aubergine • Riz • Tomate',
    icon: '🍆',
  ),
  _RecipeData(
    title: 'Courgettes farcies au riz',
    time: '45 min',
    detail: 'Courgette • Riz • Herbes',
    icon: '🥒',
  ),
  _RecipeData(
    title: 'Poivrons farcis végétariens',
    time: '50 min',
    detail: 'Poivron • Quinoa • Feta',
    icon: '🫑',
  ),
  _RecipeData(
    title: 'Tomates farcies à la viande',
    time: '55 min',
    detail: 'Tomates • Bœuf • Riz',
    icon: '🍅',
  ),
  _RecipeData(
    title: 'Chou-fleur rôti aux épices',
    time: '40 min',
    detail: 'Chou-fleur • Paprika • Yaourt',
    icon: '🥦',
  ),
  _RecipeData(
    title: 'Brocoli gratiné au cheddar',
    time: '35 min',
    detail: 'Brocoli • Cheddar • Crème',
    icon: '🥦',
  ),
  _RecipeData(
    title: 'Poêlée de haricots verts',
    time: '20 min',
    detail: 'Haricots verts • Ail • Amandes',
    icon: '🫛',
  ),
  _RecipeData(
    title: 'Parmentier de patate douce',
    time: '55 min',
    detail: 'Patate douce • Lentilles • Oignon',
    icon: '🍠',
  ),
  _RecipeData(
    title: 'Wok de tofu croustillant',
    time: '30 min',
    detail: 'Tofu • Brocoli • Sauce soja',
    icon: '🥡',
  ),
  _RecipeData(
    title: 'Tofu au curry rouge',
    time: '35 min',
    detail: 'Tofu • Lait de coco • Curry',
    icon: '🍛',
  ),
  _RecipeData(
    title: 'Boulettes végétariennes',
    time: '35 min',
    detail: 'Lentilles • Avoine • Épices',
    icon: '🧆',
  ),
  _RecipeData(
    title: 'Falafels au four',
    time: '40 min',
    detail: 'Pois chiches • Persil • Cumin',
    icon: '🧆',
  ),
  _RecipeData(
    title: 'Burgers de haricots noirs',
    time: '35 min',
    detail: 'Haricots noirs • Avocat • Salade',
    icon: '🍔',
  ),
  _RecipeData(
    title: 'Wraps au poulet et crudités',
    time: '20 min',
    detail: 'Poulet • Laitue • Carotte',
    icon: '🌯',
  ),
  _RecipeData(
    title: 'Tacos de poisson',
    time: '30 min',
    detail: 'Poisson • Chou • Citron vert',
    icon: '🌮',
  ),
  _RecipeData(
    title: 'Burritos aux haricots rouges',
    time: '30 min',
    detail: 'Haricots rouges • Riz • Maïs',
    icon: '🌯',
  ),
  _RecipeData(
    title: 'Keftas d’agneau et semoule',
    time: '40 min',
    detail: 'Agneau • Persil • Semoule',
    icon: '🍢',
  ),
  _RecipeData(
    title: 'Boulettes de bœuf à la tomate',
    time: '40 min',
    detail: 'Bœuf • Tomates • Basilic',
    icon: '🍝',
  ),
  _RecipeData(
    title: 'Escalopes de poulet panées',
    time: '25 min',
    detail: 'Poulet • Chapelure • Citron',
    icon: '🍗',
  ),
  _RecipeData(
    title: 'Poulet basquaise',
    time: '1 h',
    detail: 'Poulet • Poivrons • Tomates',
    icon: '🍗',
  ),
  _RecipeData(
    title: 'Émincé de dinde à la crème',
    time: '30 min',
    detail: 'Dinde • Champignons • Crème',
    icon: '🍗',
  ),
  _RecipeData(
    title: 'Sauté de porc au gingembre',
    time: '35 min',
    detail: 'Porc • Gingembre • Sauce soja',
    icon: '🥘',
  ),
  _RecipeData(
    title: 'Magret de canard aux pommes',
    time: '35 min',
    detail: 'Canard • Pommes • Miel',
    icon: '🦆',
  ),
  _RecipeData(
    title: 'Steak haché sauce échalote',
    time: '25 min',
    detail: 'Bœuf • Échalote • Pommes de terre',
    icon: '🥩',
  ),
  _RecipeData(
    title: 'Boulettes de dinde au citron',
    time: '35 min',
    detail: 'Dinde • Citron • Persil',
    icon: '🍋',
  ),
  _RecipeData(
    title: 'Saucisses lentilles',
    time: '50 min',
    detail: 'Saucisses • Lentilles • Carotte',
    icon: '🍲',
  ),
  _RecipeData(
    title: 'Saumon teriyaki et riz',
    time: '30 min',
    detail: 'Saumon • Sauce teriyaki • Riz',
    icon: '🐟',
  ),
  _RecipeData(
    title: 'Truite aux amandes',
    time: '25 min',
    detail: 'Truite • Amandes • Citron',
    icon: '🐟',
  ),
  _RecipeData(
    title: 'Crevettes à l’ail',
    time: '20 min',
    detail: 'Crevettes • Ail • Persil',
    icon: '🦐',
  ),
  _RecipeData(
    title: 'Moules marinières',
    time: '30 min',
    detail: 'Moules • Échalote • Persil',
    icon: '🦪',
  ),
  _RecipeData(
    title: 'Filet de colin en croûte',
    time: '35 min',
    detail: 'Colin • Chapelure • Herbes',
    icon: '🐟',
  ),
  _RecipeData(
    title: 'Gratin de ravioles aux épinards',
    time: '35 min',
    detail: 'Ravioles • Épinards • Crème',
    icon: '🧀',
  ),
  _RecipeData(
    title: 'Cannellonis ricotta-épinards',
    time: '55 min',
    detail: 'Pâtes • Ricotta • Épinards',
    icon: '🍝',
  ),
  _RecipeData(
    title: 'Gnocchis poêlés à la sauge',
    time: '20 min',
    detail: 'Gnocchis • Sauge • Parmesan',
    icon: '🥔',
  ),
  _RecipeData(
    title: 'Gratin de courgettes',
    time: '40 min',
    detail: 'Courgette • Œufs • Fromage',
    icon: '🥒',
  ),
  _RecipeData(
    title: 'Tarte aux poireaux',
    time: '45 min',
    detail: 'Poireaux • Crème • Pâte feuilletée',
    icon: '🥧',
  ),
  _RecipeData(
    title: 'Clafoutis salé aux tomates cerises',
    time: '40 min',
    detail: 'Tomates • Œufs • Basilic',
    icon: '🍅',
  ),
  _RecipeData(
    title: 'Pizza margherita maison',
    time: '35 min',
    detail: 'Tomate • Mozzarella • Basilic',
    icon: '🍕',
  ),
  _RecipeData(
    title: 'Pizza aux légumes grillés',
    time: '40 min',
    detail: 'Courgette • Poivron • Aubergine',
    icon: '🍕',
  ),
  _RecipeData(
    title: 'Flammekueche traditionnelle',
    time: '30 min',
    detail: 'Pâte fine • Oignon • Crème',
    icon: '🥧',
  ),
  _RecipeData(
    title: 'Tarte fine aux champignons',
    time: '35 min',
    detail: 'Champignons • Fromage frais • Thym',
    icon: '🥧',
  ),
  _RecipeData(
    title: 'Pain perdu salé au fromage',
    time: '15 min',
    detail: 'Pain • Œufs • Fromage',
    icon: '🍞',
  ),
  _RecipeData(
    title: 'Bruschettas tomate-basilic',
    time: '15 min',
    detail: 'Pain • Tomates • Basilic',
    icon: '🍅',
  ),
  _RecipeData(
    title: 'Sandwich chaud au chèvre',
    time: '15 min',
    detail: 'Pain • Chèvre • Miel',
    icon: '🥪',
  ),
  _RecipeData(
    title: 'Pommes de terre rissolées',
    time: '30 min',
    detail: 'Pommes de terre • Ail • Romarin',
    icon: '🥔',
  ),
  _RecipeData(
    title: 'Purée maison et légumes',
    time: '35 min',
    detail: 'Pommes de terre • Carottes • Beurre',
    icon: '🥔',
  ),
  _RecipeData(
    title: 'Polenta crémeuse aux champignons',
    time: '35 min',
    detail: 'Polenta • Champignons • Parmesan',
    icon: '🍄',
  ),
  _RecipeData(
    title: 'Boulgour aux légumes rôtis',
    time: '35 min',
    detail: 'Boulgour • Courge • Pois chiches',
    icon: '🥣',
  ),
  _RecipeData(
    title: 'Orge perlé façon risotto',
    time: '45 min',
    detail: 'Orge • Champignons • Parmesan',
    icon: '🍚',
  ),
  _RecipeData(
    title: 'Riz au lait à la cannelle',
    time: '40 min',
    detail: 'Riz • Lait • Cannelle',
    icon: '🍚',
  ),
  _RecipeData(
    title: 'Porridge pomme et noisettes',
    time: '12 min',
    detail: 'Flocons d’avoine • Pomme • Noisettes',
    icon: '🥣',
  ),
  _RecipeData(
    title: 'Pancakes à la banane',
    time: '20 min',
    detail: 'Banane • Œufs • Farine',
    icon: '🥞',
  ),
  _RecipeData(
    title: 'Pain perdu aux fruits rouges',
    time: '18 min',
    detail: 'Pain • Lait • Fruits rouges',
    icon: '🍓',
  ),
  _RecipeData(
    title: 'Compote pommes-poires',
    time: '25 min',
    detail: 'Pommes • Poires • Vanille',
    icon: '🍐',
  ),
  _RecipeData(
    title: 'Crumble aux pommes',
    time: '45 min',
    detail: 'Pommes • Farine • Beurre',
    icon: '🍎',
  ),
  _RecipeData(
    title: 'Clafoutis aux cerises',
    time: '50 min',
    detail: 'Cerises • Œufs • Lait',
    icon: '🍒',
  ),
  _RecipeData(
    title: 'Muffins salés courgette-feta',
    time: '35 min',
    detail: 'Courgette • Feta • Herbes',
    icon: '🧁',
  ),
  _RecipeData(
    title: 'Cake aux olives et au chèvre',
    time: '55 min',
    detail: 'Olives • Chèvre • Farine',
    icon: '🍞',
  ),
  _RecipeData(
    title: 'Buddha bowl patate douce',
    time: '35 min',
    detail: 'Patate douce • Quinoa • Avocat',
    icon: '🥑',
  ),
  _RecipeData(
    title: 'Aloo gobi indien',
    time: '40 min',
    detail: 'Chou-fleur • Pomme de terre • Curry',
    icon: '🍛',
  ),
  _RecipeData(
    title: 'Moussaka végétarienne',
    time: '1 h 15',
    detail: 'Aubergine • Lentilles • Béchamel',
    icon: '🍆',
  ),
  _RecipeData(
    title: 'Harira marocaine',
    time: '1 h',
    detail: 'Lentilles • Tomates • Pois chiches',
    icon: '🥣',
  ),
  _RecipeData(
    title: 'Soupe miso aux nouilles',
    time: '20 min',
    detail: 'Miso • Nouilles • Tofu',
    icon: '🍜',
  ),
];

const Map<String, String> _recipePreparations = {
  'Gratin de pâtes au fromage':
      'Faites cuire les pâtes al dente et mélangez-les avec la crème et le fromage. Versez dans un plat, ajoutez du fromage dessus et faites gratiner jusqu’à ce que le dessus soit doré.',
  'Salade composée':
      'Lavez et essorez la laitue, puis coupez les tomates et le fromage. Mélangez juste avant de servir et assaisonnez avec une vinaigrette.',
  'Ratatouille provençale':
      'Coupez l’aubergine, la courgette et les tomates en morceaux. Faites revenir les légumes séparément dans un peu d’huile, puis réunissez-les et laissez mijoter doucement jusqu’à ce qu’ils soient tendres.',
  'Quiche lorraine':
      'Foncez un moule avec la pâte et faites revenir les lardons. Répartissez-les sur la pâte, ajoutez les œufs battus avec la crème et enfournez jusqu’à ce que la garniture soit prise et dorée.',
  'Lasagnes bolognaises':
      'Faites revenir le bœuf, ajoutez la tomate et laissez mijoter. Alternez dans un plat des couches de sauce et de pâtes, puis enfournez jusqu’à ce que les pâtes soient tendres et le dessus gratiné.',
  'Risotto aux champignons':
      'Faites dorer les champignons puis réservez-les. Nacrez le riz dans une casserole et ajoutez du bouillon chaud louche par louche en remuant; incorporez les champignons et le parmesan en fin de cuisson.',
  'Curry de pois chiches':
      'Faites revenir les épices, ajoutez les pois chiches et le lait de coco. Laissez mijoter jusqu’à ce que la sauce épaississe et servez avec du riz.',
  'Soupe de légumes maison':
      'Coupez les carottes, le poireau et les pommes de terre. Faites-les cuire dans un bouillon jusqu’à ce qu’ils soient tendres, puis mixez ou servez avec les morceaux.',
  'Omelette aux fines herbes':
      'Battez les œufs avec le persil et la ciboulette ciselés. Versez dans une poêle chaude légèrement huilée et faites cuire jusqu’à la consistance souhaitée.',
  'Tarte aux tomates et moutarde':
      'Étalez la moutarde sur la pâte, disposez les tomates en tranches et assaisonnez. Faites cuire au four jusqu’à ce que la pâte soit croustillante.',
  'Poulet rôti au citron':
      'Assaisonnez le poulet, garnissez-le de citron et de thym, puis placez-le dans un plat. Faites rôtir en l’arrosant régulièrement jusqu’à cuisson complète.',
  'Bœuf bourguignon':
      'Faites dorer les morceaux de bœuf, ajoutez les carottes et le vin rouge. Couvrez et laissez mijoter à feu doux jusqu’à ce que la viande soit fondante.',
  'Chili sin carne':
      'Faites revenir l’oignon et les épices, puis ajoutez les tomates, les haricots rouges et le maïs. Laissez mijoter et servez avec du riz ou du pain.',
  'Couscous aux légumes':
      'Faites mijoter les légumes et les pois chiches dans un bouillon épicé jusqu’à ce qu’ils soient tendres. Réhydratez la semoule à part et servez avec le bouillon.',
  'Tajine de poulet aux olives':
      'Faites dorer le poulet avec les épices, ajoutez un peu d’eau et laissez cuire à couvert. Incorporez les olives et le citron confit en fin de cuisson.',
  'Brandade de morue':
      'Faites cuire la morue et les pommes de terre séparément. Écrasez-les avec l’ail et un filet d’huile, puis passez la préparation au four pour la faire dorer.',
  'Saumon en papillote':
      'Déposez le saumon et les légumes sur du papier cuisson, ajoutez le citron et assaisonnez. Fermez la papillote et faites cuire au four jusqu’à ce que le poisson soit opaque et se détache facilement.',
  'Cabillaud à la provençale':
      'Faites revenir les tomates avec les olives et les aromates. Ajoutez le cabillaud et laissez cuire doucement à couvert jusqu’à ce que sa chair se détache en flocons.',
  'Gratin dauphinois':
      'Coupez finement les pommes de terre et frottez le plat avec l’ail. Disposez-les avec la crème, assaisonnez et enfournez jusqu’à ce qu’elles soient fondantes et le dessus doré.',
  'Hachis parmentier':
      'Faites revenir le bœuf avec l’oignon et préparez une purée. Étalez la viande dans un plat, recouvrez de purée et faites gratiner au four.',
  'Croque-monsieur gratiné':
      'Garnissez le pain de jambon et d’emmental, puis refermez les sandwiches. Faites-les dorer à la poêle ou au four jusqu’à ce que le fromage soit fondu.',
  'Tartiflette savoyarde':
      'Faites cuire les pommes de terre et revenir l’oignon. Disposez-les dans un plat avec le reblochon, puis enfournez jusqu’à ce que le fromage soit fondu et doré.',
  'Pâtes carbonara':
      'Faites cuire les pâtes et dorer les lardons. Hors du feu, mélangez les pâtes chaudes avec les œufs battus et le parmesan, puis ajoutez les lardons.',
  'Pâtes au pesto de basilic':
      'Mixez le basilic avec les pignons, le fromage et l’huile pour obtenir un pesto. Faites cuire les pâtes, égouttez-les en gardant un peu d’eau de cuisson et mélangez avec le pesto.',
  'Penne à l’arrabbiata':
      'Faites revenir l’ail et le piment, ajoutez les tomates et laissez réduire. Faites cuire les penne, puis mélangez-les à la sauce.',
  'Nouilles sautées aux légumes':
      'Faites cuire les nouilles puis égouttez-les. Saisissez le chou et les carottes émincés au wok, ajoutez les nouilles et faites sauter avec la sauce.',
  'Pad thaï aux crevettes':
      'Réhydratez les nouilles de riz. Faites sauter les crevettes, ajoutez les nouilles et la sauce, puis mélangez avec les cacahuètes concassées et un trait de citron vert.',
  'Riz cantonais maison':
      'Faites cuire et refroidir le riz. Brouillez les œufs, ajoutez les petits pois et le riz, puis faites sauter le tout jusqu’à ce que ce soit bien chaud.',
  'Paella aux fruits de mer':
      'Faites revenir les aromates et le riz, puis ajoutez le bouillon safrané. Incorporez les fruits de mer et laissez cuire sans trop remuer jusqu’à absorption du liquide.',
  'Bowl de quinoa et avocat':
      'Faites cuire le quinoa et laissez-le tiédir. Répartissez-le dans des bols avec l’avocat tranché et les pois chiches, puis ajoutez une sauce citronnée.',
  'Salade grecque':
      'Coupez le concombre et les tomates, puis ajoutez la feta et les olives. Assaisonnez d’huile d’olive et d’origan au moment de servir.',
  'Salade niçoise':
      'Faites cuire les œufs et les haricots verts, puis laissez refroidir. Assemblez avec le thon et les légumes, et assaisonnez juste avant de servir.',
  'Salade de lentilles':
      'Faites cuire les lentilles jusqu’à ce qu’elles soient tendres, puis égouttez-les. Mélangez avec la carotte et l’échalote finement coupées et une vinaigrette.',
  'Taboulé libanais':
      'Faites gonfler le boulgour, puis égouttez-le si nécessaire. Hachez finement le persil et la menthe, mélangez avec le boulgour et assaisonnez généreusement au citron.',
  'Salade César au poulet':
      'Faites cuire le poulet à la poêle puis tranchez-le. Mélangez la laitue avec les croûtons et la sauce, ajoutez le poulet et servez aussitôt.',
  'Gaspacho andalou':
      'Coupez les tomates, le poivron et le concombre, puis mixez-les avec l’assaisonnement. Réservez au frais et servez bien froid.',
  'Velouté de potimarron':
      'Coupez le potimarron et faites-le cuire dans un bouillon jusqu’à ce qu’il soit tendre. Mixez avec la crème et une pincée de muscade.',
  'Soupe à l’oignon gratinée':
      'Faites cuire les oignons émincés à feu doux jusqu’à ce qu’ils soient bien fondants et dorés. Ajoutez le bouillon, répartissez dans des bols avec du pain et du comté, puis faites gratiner.',
  'Minestrone italien':
      'Faites mijoter les légumes et les haricots dans le bouillon. Ajoutez les pâtes en fin de cuisson et poursuivez jusqu’à ce qu’elles soient tendres.',
  'Velouté de petits pois':
      'Faites cuire les petits pois dans un bouillon, puis mixez avec la menthe. Ajoutez la crème et réchauffez doucement sans faire bouillir.',
  'Galettes de sarrasin complètes':
      'Préparez et faites cuire les galettes de sarrasin dans une poêle chaude. Garnissez chacune de jambon et d’œuf, ajoutez le fromage et repliez les bords.',
  'Crêpes aux champignons':
      'Faites dorer les champignons et mélangez-les avec le fromage. Garnissez les crêpes et repliez-les, puis réchauffez quelques minutes à la poêle.',
  'Frittata aux légumes':
      'Faites revenir les légumes jusqu’à ce qu’ils soient tendres. Versez les œufs battus par-dessus et laissez cuire à feu doux, en terminant éventuellement sous le gril.',
  'Œufs cocotte aux épinards':
      'Répartissez les épinards et la crème dans des ramequins, cassez un œuf dans chacun. Faites cuire au bain-marie jusqu’à ce que le blanc soit pris.',
  'Shakshuka aux poivrons':
      'Faites mijoter les poivrons et les tomates avec les épices jusqu’à obtenir une sauce épaisse. Creusez des nids, ajoutez les œufs et couvrez jusqu’à ce qu’ils soient cuits.',
  'Aubergines farcies':
      'Faites précuire les aubergines coupées en deux et évidez-les. Mélangez leur chair avec le riz et la tomate, garnissez les coques et enfournez jusqu’à tendreté.',
  'Courgettes farcies au riz':
      'Faites cuire le riz et évidez les courgettes. Mélangez le riz avec les herbes et la chair prélevée, farcissez les courgettes et faites cuire au four.',
  'Poivrons farcis végétariens':
      'Faites cuire le quinoa et mélangez-le avec la feta émiettée. Garnissez les poivrons évidés et enfournez jusqu’à ce qu’ils soient tendres.',
  'Tomates farcies à la viande':
      'Évidez les tomates et mélangez leur pulpe avec le bœuf et le riz. Garnissez les tomates, replacez leurs chapeaux et faites cuire au four jusqu’à cuisson complète de la farce.',
  'Chou-fleur rôti aux épices':
      'Détaillez le chou-fleur en bouquets, enrobez-les d’huile et de paprika. Faites rôtir jusqu’à ce qu’ils soient tendres et dorés, puis servez avec le yaourt.',
  'Brocoli gratiné au cheddar':
      'Faites cuire le brocoli jusqu’à ce qu’il soit juste tendre. Nappez de crème et de cheddar, puis faites gratiner jusqu’à ce que le fromage soit doré.',
  'Poêlée de haricots verts':
      'Faites cuire les haricots verts puis égouttez-les. Faites revenir l’ail, ajoutez les haricots et les amandes et faites sauter quelques minutes.',
  'Parmentier de patate douce':
      'Faites cuire les patates douces et écrasez-les en purée. Faites revenir les lentilles avec l’oignon, recouvrez de purée et faites gratiner.',
  'Wok de tofu croustillant':
      'Coupez le tofu en dés et faites-le dorer jusqu’à ce qu’il soit croustillant. Ajoutez le brocoli et la sauce soja, puis faites sauter jusqu’à ce que les légumes soient tendres.',
  'Tofu au curry rouge':
      'Faites dorer le tofu, puis ajoutez la pâte de curry et le lait de coco. Laissez mijoter jusqu’à ce que la sauce épaississe et servez avec du riz.',
  'Boulettes végétariennes':
      'Écrasez les lentilles et mélangez-les avec l’avoine et les épices. Formez des boulettes et faites-les dorer à la poêle ou au four jusqu’à ce qu’elles soient fermes.',
  'Falafels au four':
      'Mixez les pois chiches avec le persil, le cumin et l’assaisonnement sans réduire en purée lisse. Formez des boulettes et faites cuire au four jusqu’à ce qu’elles soient dorées.',
  'Burgers de haricots noirs':
      'Écrasez les haricots noirs avec les épices et façonnez des galettes. Faites-les dorer à la poêle, puis garnissez les pains avec l’avocat et la salade.',
  'Wraps au poulet et crudités':
      'Faites cuire le poulet et coupez-le en lanières. Garnissez les tortillas de poulet, laitue et carotte râpée, ajoutez la sauce puis roulez-les.',
  'Tacos de poisson':
      'Faites cuire le poisson à la poêle avec l’assaisonnement et émiettez-le. Garnissez les tortillas de poisson et de chou émincé, puis ajoutez du citron vert.',
  'Burritos aux haricots rouges':
      'Réchauffez les haricots rouges, le riz et le maïs ensemble. Répartissez la garniture dans les tortillas, repliez les côtés et roulez fermement.',
  'Keftas d’agneau et semoule':
      'Mélangez l’agneau avec le persil et les épices, puis façonnez des keftas. Faites-les griller jusqu’à cuisson complète et servez avec la semoule préparée à part.',
  'Boulettes de bœuf à la tomate':
      'Façonnez le bœuf en boulettes et faites-les dorer. Ajoutez les tomates et le basilic, puis laissez mijoter jusqu’à cuisson complète des boulettes.',
  'Escalopes de poulet panées':
      'Passez les escalopes dans l’œuf battu puis dans la chapelure. Faites-les dorer dans une poêle jusqu’à cuisson complète et servez avec du citron.',
  'Poulet basquaise':
      'Faites dorer le poulet, puis faites revenir les poivrons et les tomates. Réunissez le tout et laissez mijoter à couvert jusqu’à cuisson complète.',
  'Émincé de dinde à la crème':
      'Faites dorer la dinde émincée puis ajoutez les champignons. Incorporez la crème et laissez cuire doucement jusqu’à ce que la viande soit bien cuite.',
  'Sauté de porc au gingembre':
      'Faites sauter le porc en fines lamelles à feu vif. Ajoutez le gingembre et la sauce soja, puis poursuivez la cuisson jusqu’à ce que la viande soit cuite.',
  'Magret de canard aux pommes':
      'Quadrillez la peau du magret et faites-le cuire côté peau pour faire fondre la graisse, puis retournez-le et terminez selon la cuisson souhaitée. Faites dorer les pommes avec le miel et servez avec la viande reposée.',
  'Steak haché sauce échalote':
      'Faites cuire les pommes de terre en accompagnement. Saisissez les steaks à la poêle, faites revenir l’échalote dans la même poêle et déglacez pour préparer la sauce.',
  'Boulettes de dinde au citron':
      'Mélangez la dinde avec le persil et le zeste de citron, puis formez des boulettes. Faites-les dorer et cuire à cœur dans une poêle avec un peu de jus de citron.',
  'Saucisses lentilles':
      'Faites revenir les carottes, ajoutez les lentilles et couvrez de bouillon. Ajoutez les saucisses et laissez mijoter jusqu’à ce que les lentilles soient tendres et les saucisses cuites.',
  'Saumon teriyaki et riz':
      'Faites cuire le riz. Saisissez le saumon, ajoutez la sauce teriyaki et retournez-le pour le laquer jusqu’à ce qu’il soit cuit à cœur.',
  'Truite aux amandes':
      'Faites dorer les amandes à sec puis réservez-les. Faites cuire la truite à la poêle, ajoutez les amandes et un filet de citron avant de servir.',
  'Crevettes à l’ail':
      'Faites revenir l’ail dans un peu d’huile, ajoutez les crevettes et faites-les cuire jusqu’à ce qu’elles soient roses et opaques. Parsemez de persil.',
  'Moules marinières':
      'Faites revenir l’échalote, ajoutez les moules et un peu de liquide, puis couvrez. Faites cuire en remuant jusqu’à ce que les coquilles s’ouvrent et jetez celles qui restent fermées.',
  'Filet de colin en croûte':
      'Recouvrez le colin de chapelure mélangée aux herbes. Faites cuire au four jusqu’à ce que la croûte soit dorée et le poisson opaque à cœur.',
  'Gratin de ravioles aux épinards':
      'Faites tomber les épinards et disposez-les dans un plat avec les ravioles. Nappez de crème et faites gratiner jusqu’à ce que le dessus soit doré.',
  'Cannellonis ricotta-épinards':
      'Mélangez la ricotta avec les épinards cuits et farcissez les cannellonis. Nappez de sauce tomate et faites cuire au four jusqu’à ce que les pâtes soient tendres.',
  'Gnocchis poêlés à la sauge':
      'Faites dorer les gnocchis à la poêle. Ajoutez la sauge et le parmesan, mélangez et servez dès que le fromage commence à fondre.',
  'Gratin de courgettes':
      'Coupez les courgettes et disposez-les dans un plat. Versez les œufs battus assaisonnés, ajoutez le fromage et enfournez jusqu’à ce que le gratin soit pris et doré.',
  'Tarte aux poireaux':
      'Faites fondre les poireaux à la poêle et laissez-les tiédir. Répartissez-les sur la pâte, ajoutez la crème assaisonnée et enfournez jusqu’à ce que la pâte soit dorée.',
  'Clafoutis salé aux tomates cerises':
      'Répartissez les tomates cerises et le basilic dans un plat beurré. Versez dessus les œufs battus avec la préparation à clafoutis et faites cuire jusqu’à ce que le centre soit pris.',
  'Pizza margherita maison':
      'Étalez la pâte, garnissez-la de tomate et de mozzarella. Faites cuire dans un four très chaud jusqu’à ce que la pâte soit dorée, puis ajoutez le basilic.',
  'Pizza aux légumes grillés':
      'Faites griller les courgettes, poivrons et aubergines en tranches. Garnissez la pâte de sauce et de légumes, puis enfournez jusqu’à ce que la pâte soit cuite.',
  'Flammekueche traditionnelle':
      'Étalez finement la pâte et recouvrez-la de crème assaisonnée. Ajoutez les oignons émincés et les lardons, puis faites cuire à four très chaud jusqu’à ce que les bords soient croustillants.',
  'Tarte fine aux champignons':
      'Faites revenir les champignons pour évaporer leur eau. Étalez le fromage frais sur la pâte, ajoutez les champignons et le thym, puis enfournez jusqu’à ce que la pâte soit dorée.',
  'Pain perdu salé au fromage':
      'Battez les œufs et trempez-y les tranches de pain. Faites-les dorer à la poêle, ajoutez le fromage et poursuivez la cuisson jusqu’à ce qu’il soit fondu.',
  'Bruschettas tomate-basilic':
      'Faites griller les tranches de pain. Garnissez-les de tomates coupées, de basilic et d’un filet d’huile, puis servez sans attendre.',
  'Sandwich chaud au chèvre':
      'Garnissez le pain de chèvre et d’un peu de miel. Faites griller au four ou à la poêle jusqu’à ce que le pain soit doré et le fromage fondant.',
  'Pommes de terre rissolées':
      'Coupez les pommes de terre en dés et séchez-les. Faites-les dorer dans une poêle avec l’ail et le romarin en remuant jusqu’à ce qu’elles soient tendres à cœur.',
  'Purée maison et légumes':
      'Faites cuire séparément les pommes de terre et les carottes jusqu’à ce qu’elles soient tendres. Écrasez les pommes de terre avec le beurre et servez avec les légumes.',
  'Polenta crémeuse aux champignons':
      'Faites cuire la polenta dans le liquide en remuant jusqu’à épaississement, puis incorporez le parmesan. Faites dorer les champignons et servez-les sur la polenta.',
  'Boulgour aux légumes rôtis':
      'Faites rôtir les légumes et les pois chiches assaisonnés jusqu’à ce qu’ils soient dorés. Faites gonfler le boulgour et servez avec les légumes.',
  'Orge perlé façon risotto':
      'Faites revenir les champignons et l’orge perlé. Ajoutez du bouillon chaud progressivement en remuant jusqu’à ce que l’orge soit tendre, puis incorporez le parmesan.',
  'Riz au lait à la cannelle':
      'Faites cuire le riz à feu doux dans le lait en remuant régulièrement jusqu’à ce qu’il soit tendre et crémeux. Ajoutez la cannelle et servez chaud ou froid.',
  'Porridge pomme et noisettes':
      'Faites cuire les flocons d’avoine dans le lait ou l’eau en remuant jusqu’à obtenir une texture crémeuse. Ajoutez la pomme en morceaux et les noisettes concassées.',
  'Pancakes à la banane':
      'Écrasez la banane et mélangez-la avec les œufs et la farine. Versez de petites portions dans une poêle chaude et retournez les pancakes lorsqu’ils sont dorés dessous.',
  'Pain perdu aux fruits rouges':
      'Trempez les tranches de pain dans le lait et l’œuf battu, puis faites-les dorer à la poêle. Servez avec les fruits rouges.',
  'Compote pommes-poires':
      'Épluchez et coupez les pommes et les poires. Faites-les cuire à couvert avec un peu d’eau et la vanille jusqu’à ce qu’elles soient fondantes, puis écrasez-les.',
  'Crumble aux pommes':
      'Disposez les pommes coupées dans un plat. Sablez la farine et le beurre du bout des doigts, répartissez sur les fruits et enfournez jusqu’à ce que le crumble soit doré.',
  'Clafoutis aux cerises':
      'Disposez les cerises dans un plat beurré. Versez la pâte préparée avec les œufs et le lait, puis faites cuire jusqu’à ce que le clafoutis soit pris et légèrement doré.',
  'Muffins salés courgette-feta':
      'Râpez et égouttez la courgette, puis mélangez-la avec la feta et la pâte à muffins. Répartissez dans des moules et faites cuire jusqu’à ce qu’ils soient gonflés et dorés.',
  'Cake aux olives et au chèvre':
      'Mélangez les olives et le chèvre à la pâte à cake. Versez dans un moule et faites cuire jusqu’à ce qu’une lame ressorte propre du centre.',
  'Buddha bowl patate douce':
      'Faites rôtir la patate douce en dés et faites cuire le quinoa. Assemblez dans un bol avec l’avocat et ajoutez une sauce de votre choix.',
  'Aloo gobi indien':
      'Faites revenir les épices, ajoutez le chou-fleur et les pommes de terre en morceaux avec un peu d’eau. Couvrez et laissez cuire jusqu’à ce que les légumes soient tendres.',
  'Moussaka végétarienne':
      'Faites dorer les aubergines et mijoter les lentilles avec la tomate. Alternez les couches dans un plat, ajoutez la béchamel et faites gratiner au four.',
  'Harira marocaine':
      'Faites revenir les aromates, ajoutez les tomates, les lentilles et les pois chiches avec le bouillon. Laissez mijoter jusqu’à ce que les légumineuses soient tendres.',
  'Soupe miso aux nouilles':
      'Faites cuire les nouilles et réchauffez le bouillon avec le tofu. Délayez le miso dans un peu de bouillon hors du feu, mélangez à la soupe et servez sans faire bouillir.',
};

class _RecipeCategory {
  final String name;
  final String description;
  final String excludedIngredients;
  final Set<String> recipeTitles;
  final bool includesAllRecipes;

  const _RecipeCategory({
    required this.name,
    required this.description,
    required this.excludedIngredients,
    this.recipeTitles = const {},
    this.includesAllRecipes = false,
  });

  bool includes(_RecipeData recipe) =>
      includesAllRecipes || recipeTitles.contains(recipe.title);
}

const _veganRecipeTitles = <String>{
  'Ratatouille provençale',
  'Curry de pois chiches',
  'Soupe de légumes maison',
  'Chili sin carne',
  'Couscous aux légumes',
  'Penne à l’arrabbiata',
  'Nouilles sautées aux légumes',
  'Bowl de quinoa et avocat',
  'Salade de lentilles',
  'Taboulé libanais',
  'Gaspacho andalou',
  'Minestrone italien',
  'Aubergines farcies',
  'Courgettes farcies au riz',
  'Poêlée de haricots verts',
  'Parmentier de patate douce',
  'Wok de tofu croustillant',
  'Tofu au curry rouge',
  'Boulettes végétariennes',
  'Falafels au four',
  'Burgers de haricots noirs',
  'Burritos aux haricots rouges',
  'Bruschettas tomate-basilic',
  'Pommes de terre rissolées',
  'Buddha bowl patate douce',
  'Aloo gobi indien',
  'Harira marocaine',
};

const _vegetarianRecipeTitles = <String>{
  ..._veganRecipeTitles,
  'Gratin de pâtes au fromage',
  'Salade composée',
  'Risotto aux champignons',
  'Omelette aux fines herbes',
  'Tarte aux tomates et moutarde',
  'Gratin dauphinois',
  'Pâtes au pesto de basilic',
  'Riz cantonais maison',
  'Salade grecque',
  'Velouté de potimarron',
  'Soupe à l’oignon gratinée',
  'Velouté de petits pois',
  'Crêpes aux champignons',
  'Frittata aux légumes',
  'Œufs cocotte aux épinards',
  'Shakshuka aux poivrons',
  'Poivrons farcis végétariens',
  'Chou-fleur rôti aux épices',
  'Brocoli gratiné au cheddar',
  'Gratin de ravioles aux épinards',
  'Cannellonis ricotta-épinards',
  'Gnocchis poêlés à la sauge',
  'Gratin de courgettes',
  'Tarte aux poireaux',
  'Clafoutis salé aux tomates cerises',
  'Pizza margherita maison',
  'Pizza aux légumes grillés',
  'Tarte fine aux champignons',
  'Sandwich chaud au chèvre',
  'Purée maison et légumes',
  'Polenta crémeuse aux champignons',
  'Riz au lait à la cannelle',
  'Pancakes à la banane',
  'Compote pommes-poires',
  'Crumble aux pommes',
  'Clafoutis aux cerises',
  'Muffins salés courgette-feta',
  'Cake aux olives et au chèvre',
  'Moussaka végétarienne',
};

const _seafoodRecipeTitles = <String>{
  'Brandade de morue',
  'Saumon en papillote',
  'Cabillaud à la provençale',
  'Pad thaï aux crevettes',
  'Paella aux fruits de mer',
  'Salade niçoise',
  'Tacos de poisson',
  'Saumon teriyaki et riz',
  'Truite aux amandes',
  'Crevettes à l’ail',
  'Moules marinières',
  'Filet de colin en croûte',
};

const _glutenFreeRecipeTitles = <String>{
  'Ratatouille provençale',
  'Risotto aux champignons',
  'Curry de pois chiches',
  'Soupe de légumes maison',
  'Omelette aux fines herbes',
  'Chili sin carne',
  'Brandade de morue',
  'Saumon en papillote',
  'Cabillaud à la provençale',
  'Gratin dauphinois',
  'Paella aux fruits de mer',
  'Bowl de quinoa et avocat',
  'Salade grecque',
  'Salade niçoise',
  'Salade de lentilles',
  'Gaspacho andalou',
  'Velouté de potimarron',
  'Velouté de petits pois',
  'Frittata aux légumes',
  'Shakshuka aux poivrons',
  'Aubergines farcies',
  'Courgettes farcies au riz',
  'Poivrons farcis végétariens',
  'Tomates farcies à la viande',
  'Chou-fleur rôti aux épices',
  'Brocoli gratiné au cheddar',
  'Poêlée de haricots verts',
  'Parmentier de patate douce',
  'Buddha bowl patate douce',
  'Aloo gobi indien',
  'Truite aux amandes',
  'Crevettes à l’ail',
  'Moules marinières',
  'Boulettes de dinde au citron',
};

const _lactoseFreeRecipeTitles = <String>{
  ..._veganRecipeTitles,
  'Saumon en papillote',
  'Cabillaud à la provençale',
  'Pad thaï aux crevettes',
  'Paella aux fruits de mer',
  'Salade niçoise',
  'Tacos de poisson',
  'Saumon teriyaki et riz',
  'Truite aux amandes',
  'Crevettes à l’ail',
  'Moules marinières',
  'Boulettes de dinde au citron',
};

const _healthyRecipeTitles = <String>{
  'Ratatouille provençale',
  'Curry de pois chiches',
  'Soupe de légumes maison',
  'Saumon en papillote',
  'Cabillaud à la provençale',
  'Bowl de quinoa et avocat',
  'Salade grecque',
  'Salade niçoise',
  'Salade de lentilles',
  'Taboulé libanais',
  'Gaspacho andalou',
  'Velouté de potimarron',
  'Velouté de petits pois',
  'Frittata aux légumes',
  'Shakshuka aux poivrons',
  'Aubergines farcies',
  'Courgettes farcies au riz',
  'Poivrons farcis végétariens',
  'Chou-fleur rôti aux épices',
  'Poêlée de haricots verts',
  'Parmentier de patate douce',
  'Wok de tofu croustillant',
  'Tofu au curry rouge',
  'Boulettes végétariennes',
  'Falafels au four',
  'Wraps au poulet et crudités',
  'Tacos de poisson',
  'Buddha bowl patate douce',
  'Aloo gobi indien',
};

const _recipeCategories = <_RecipeCategory>[
  _RecipeCategory(
    name: 'Passe-partout',
    description:
        'Suggestions variées, sans préférence alimentaire particulière.',
    excludedIngredients: 'Aucun ingrédient exclu.',
    includesAllRecipes: true,
  ),
  _RecipeCategory(
    name: 'Végétarien (ovo-lacto)',
    description:
        'Plats végétaux pouvant inclure des œufs et des produits laitiers.',
    excludedIngredients: 'Viandes, poissons, crustacés et charcuterie.',
    recipeTitles: _vegetarianRecipeTitles,
  ),
  _RecipeCategory(
    name: 'Végétalien / Végan',
    description: 'Plats préparés uniquement avec des ingrédients végétaux.',
    excludedIngredients: 'Viandes, poissons, œufs, produits laitiers et miel.',
    recipeTitles: _veganRecipeTitles,
  ),
  _RecipeCategory(
    name: 'Pesco-végétarien',
    description: 'Plats végétariens avec, en plus, des produits de la mer.',
    excludedIngredients: 'Viandes et charcuteries.',
    recipeTitles: {..._vegetarianRecipeTitles, ..._seafoodRecipeTitles},
  ),
  _RecipeCategory(
    name: 'Flexitarien',
    description:
        'Cuisine variée, à dominante végétale, avec viande ou poisson à l’occasion.',
    excludedIngredients:
        'Aucun ingrédient exclu par principe : privilégier les végétaux.',
    includesAllRecipes: true,
  ),
  _RecipeCategory(
    name: 'Sans gluten',
    description:
        'Recettes sans blé, orge ni seigle dans les ingrédients indiqués.',
    excludedIngredients: 'Blé, orge, seigle et produits qui en contiennent.',
    recipeTitles: _glutenFreeRecipeTitles,
  ),
  _RecipeCategory(
    name: 'Sans lactose',
    description:
        'Recettes sans lait ni produits laitiers dans les ingrédients indiqués.',
    excludedIngredients: 'Lait animal, crème, beurre et fromages.',
    recipeTitles: _lactoseFreeRecipeTitles,
  ),
  _RecipeCategory(
    name: 'Hypocalorique / Healthy',
    description:
        'Sélection axée sur les légumes, légumineuses et protéines maigres.',
    excludedIngredients:
        'Aucun ingrédient exclu ; adaptez les matières grasses et les portions.',
    recipeTitles: _healthyRecipeTitles,
  ),
];

class RecipesScreen extends StatefulWidget {
  final String? initialProfile;

  const RecipesScreen({super.key, this.initialProfile});

  @override
  State<RecipesScreen> createState() => _RecipesScreenState();
}

class _RecipesScreenState extends State<RecipesScreen> {
  _RecipeCategory? _selectedCategory;

  @override
  void initState() {
    super.initState();
    for (final category in _recipeCategories) {
      if (category.name == widget.initialProfile) {
        _selectedCategory = category;
        break;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final visibleRecipes = _selectedCategory == null
        ? _recipes
        : _recipes.where(_selectedCategory!.includes).toList();
    return SafeArea(
      child: CustomScrollView(
        key: const ValueKey('fresho-recipes-scroll'),
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(22, 30, 22, 12),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                Text(
                  'Que cuisiner ?',
                  style: TextStyle(
                    fontSize: 34,
                    fontWeight: FontWeight.w800,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  'Parcourez les plats selon votre régime alimentaire',
                  style: TextStyle(
                    fontSize: 16,
                    color: Color(0xFF66736A),
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Classement indicatif selon les ingrédients affichés. Vérifiez les étiquettes et les risques de contamination croisée.',
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.35,
                    color: _neonMutedText,
                  ),
                ),
                Text(
                  '${visibleRecipes.length} idées de plats',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: _neonPrimary,
                  ),
                ),
                const SizedBox(height: 12),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      ChoiceChip(
                        label: const Text('Tous'),
                        selected: _selectedCategory == null,
                        onSelected: (_) =>
                            setState(() => _selectedCategory = null),
                      ),
                      const SizedBox(width: 8),
                      ..._recipeCategories.map(
                        (category) => Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: Text(category.name),
                            selected: _selectedCategory == category,
                            onSelected: (_) =>
                                setState(() => _selectedCategory = category),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_selectedCategory case final category?) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF0F7F1),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: _neonBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          category.description,
                          style: const TextStyle(
                            fontSize: 13,
                            height: 1.4,
                            fontWeight: FontWeight.w600,
                            color: _neonText,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Ingrédients exclus : ${category.excludedIngredients}',
                          style: const TextStyle(
                            fontSize: 12,
                            height: 1.4,
                            color: _neonMutedText,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ]),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(22, 0, 22, 24),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate((context, index) {
                final recipe = visibleRecipes[index];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 18),
                  child: _RecipeCard(
                    title: recipe.title,
                    time: recipe.time,
                    detail: recipe.detail,
                    icon: recipe.icon,
                    preparation: recipe.preparation,
                  ),
                );
              }, childCount: visibleRecipes.length),
            ),
          ),
        ],
      ),
    );
  }
}

class _RecipeCard extends StatelessWidget {
  final String title;
  final String time;
  final String detail;
  final String icon;
  final String preparation;

  const _RecipeCard({
    required this.title,
    required this.time,
    required this.detail,
    required this.icon,
    required this.preparation,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: _neonSurface,
        borderRadius: BorderRadius.circular(26),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 16,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: 150,
            decoration: BoxDecoration(
              color: const Color(0xFFF4F8F4),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(26),
              ),
            ),
            child: Center(
              child: Text(icon, style: const TextStyle(fontSize: 60)),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF18251C),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        detail,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF66736A),
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF4F8F4),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    time,
                    style: const TextStyle(
                      color: Color(0xFF348A45),
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Material(
            color: _neonSurface,
            child: ExpansionTile(
              tilePadding: const EdgeInsets.symmetric(horizontal: 16),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              title: const Text(
                'Préparation',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: _neonPrimary,
                ),
              ),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    preparation,
                    style: const TextStyle(
                      fontSize: 14,
                      height: 1.5,
                      color: _neonText,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class ProfileScreen extends StatefulWidget {
  final int productCount;
  final String userName;
  final String? avatarData;
  final String fridgeName;
  final String dietProfile;
  final VoidCallback? onFridgePressed;
  final bool notificationsEnabled;
  final FreshoTheme selectedTheme;
  final FreshoLanguage language;
  final Future<void> Function(bool)? onNotificationsChanged;
  final Future<void> Function(FreshoTheme)? onThemeChanged;
  final Future<void> Function(FreshoLanguage)? onLanguageChanged;

  const ProfileScreen({
    super.key,
    this.productCount = 5,
    this.userName = '',
    this.avatarData,
    this.fridgeName = 'Fresho Kitchen',
    this.dietProfile = 'Passe-partout',
    this.onFridgePressed,
    this.notificationsEnabled = true,
    this.selectedTheme = FreshoTheme.classic,
    this.language = FreshoLanguage.french,
    this.onNotificationsChanged,
    this.onThemeChanged,
    this.onLanguageChanged,
  });

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final ImagePicker _imagePicker = ImagePicker();
  XFile? _profilePhoto;

  Future<void> _chooseProfilePhoto() async {
    try {
      final photo = await _imagePicker.pickImage(source: ImageSource.gallery);
      if (mounted && photo != null) {
        setState(() => _profilePhoto = photo);
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Impossible de choisir la photo de profil : ${error.message ?? error.code}',
          ),
        ),
      );
    } on MissingPluginException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'La sélection de photo est indisponible : ${error.message}',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(22, 30, 22, 120),
        children: [
          Text(
            widget.language == FreshoLanguage.french
                ? 'Mon profil'
                : 'My profile',
            style: TextStyle(
              fontSize: 34,
              fontWeight: FontWeight.w800,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 24),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: _neonSurface,
              borderRadius: BorderRadius.circular(26),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.05),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              children: [
                Semantics(
                  button: true,
                  label: 'Choisir une photo de profil',
                  child: GestureDetector(
                    onTap: _chooseProfilePhoto,
                    child: Stack(
                      children: [
                        Container(
                          width: 72,
                          height: 72,
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [Color(0xFFDFF2E2), Color(0xFFB9E0C0)],
                            ),
                            shape: BoxShape.circle,
                          ),
                          child: ClipOval(
                            child: _profilePhoto == null
                                ? widget.avatarData != null
                                      ? Image.memory(
                                          base64Decode(widget.avatarData!),
                                          fit: BoxFit.cover,
                                        )
                                      : const Icon(
                                          Icons.person_rounded,
                                          color: Color(0xFF348A45),
                                          size: 40,
                                        )
                                : kIsWeb
                                ? Image.network(
                                    _profilePhoto!.path,
                                    fit: BoxFit.cover,
                                  )
                                : Image.file(
                                    File(_profilePhoto!.path),
                                    fit: BoxFit.cover,
                                  ),
                          ),
                        ),
                        Positioned(
                          right: 0,
                          bottom: 0,
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: const BoxDecoration(
                              color: Color(0xFF348A45),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.camera_alt_rounded,
                              color: Colors.white,
                              size: 13,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Pseudo du frigo',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF66736A),
                        ),
                      ),
                      SizedBox(height: 3),
                      Text(
                        widget.fridgeName,
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF18251C),
                        ),
                      ),
                      SizedBox(height: 3),
                      if (widget.userName.isNotEmpty)
                        Text(
                          widget.userName,
                          style: const TextStyle(
                            fontSize: 13,
                            color: Color(0xFF66736A),
                          ),
                        ),
                      Text(
                        'Profil alimentaire : ${widget.dietProfile}',
                        style: TextStyle(
                          fontSize: 13,
                          color: Color(0xFF66736A),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          _ProfileRow(
            title: widget.language == FreshoLanguage.french
                ? 'Mon frigo'
                : 'My fridge',
            subtitle: widget.language == FreshoLanguage.french
                ? '${widget.productCount} produits à consulter'
                : '${widget.productCount} products to view',
            icon: Icons.kitchen_outlined,
            onTap: widget.onFridgePressed,
          ),
          _ProfileRow(
            title: widget.language == FreshoLanguage.french
                ? 'La chaîne du froid'
                : 'The cold chain',
            subtitle: widget.language == FreshoLanguage.french
                ? 'Conserver les aliments à la bonne température'
                : 'Keep food at the right temperature',
            icon: Icons.ac_unit_rounded,
            onTap: () => _openProfileArticle(context, const _ColdChainScreen()),
          ),
          _ProfileRow(
            title: widget.language == FreshoLanguage.french
                ? 'Les trois principes d’une alimentation saine'
                : 'Three principles of healthy eating',
            subtitle: widget.language == FreshoLanguage.french
                ? 'Variété, équilibre et modération'
                : 'Variety, balance and moderation',
            icon: Icons.health_and_safety_outlined,
            onTap: () =>
                _openProfileArticle(context, const _HealthyEatingScreen()),
          ),
          _ProfileRow(
            title: widget.language == FreshoLanguage.french
                ? 'Les piliers essentiels d’un bon aliment'
                : 'Essential pillars of good food',
            subtitle: widget.language == FreshoLanguage.french
                ? 'Qualité, nutrition, sécurité et durabilité'
                : 'Quality, nutrition, safety and sustainability',
            icon: Icons.eco_outlined,
            onTap: () =>
                _openProfileArticle(context, const _GoodFoodPillarsScreen()),
          ),
          _ProfileRow(
            title: widget.language == FreshoLanguage.french
                ? 'Préférences'
                : 'Preferences',
            icon: Icons.tune_rounded,
            onTap: () => _openProfileArticle(
              context,
              _PreferencesScreen(
                notificationsEnabled: widget.notificationsEnabled,
                selectedTheme: widget.selectedTheme,
                language: widget.language,
                onNotificationsChanged: widget.onNotificationsChanged,
                onThemeChanged: widget.onThemeChanged,
              ),
            ),
          ),
          _ProfileRow(
            title: widget.language == FreshoLanguage.french
                ? 'Paramètres'
                : 'Settings',
            icon: Icons.settings_outlined,
            onTap: () => _openProfileArticle(
              context,
              _LanguageSettingsScreen(
                language: widget.language,
                onLanguageChanged: widget.onLanguageChanged,
              ),
            ),
          ),
          _ProfileRow(
            title: widget.language == FreshoLanguage.french
                ? 'Aide et support'
                : 'Help and support',
            icon: Icons.help_outline_rounded,
            onTap: () => _openProfileArticle(
              context,
              _SupportScreen(language: widget.language),
            ),
          ),
        ],
      ),
    );
  }
}

class _PreferencesScreen extends StatefulWidget {
  final bool notificationsEnabled;
  final FreshoTheme selectedTheme;
  final FreshoLanguage language;
  final Future<void> Function(bool)? onNotificationsChanged;
  final Future<void> Function(FreshoTheme)? onThemeChanged;

  const _PreferencesScreen({
    required this.notificationsEnabled,
    required this.selectedTheme,
    required this.language,
    required this.onNotificationsChanged,
    required this.onThemeChanged,
  });

  @override
  State<_PreferencesScreen> createState() => _PreferencesScreenState();
}

class _PreferencesScreenState extends State<_PreferencesScreen> {
  late bool _notificationsEnabled;
  late FreshoTheme _selectedTheme;

  @override
  void initState() {
    super.initState();
    _notificationsEnabled = widget.notificationsEnabled;
    _selectedTheme = widget.selectedTheme;
  }

  @override
  void didUpdateWidget(covariant _PreferencesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    _notificationsEnabled = widget.notificationsEnabled;
    _selectedTheme = widget.selectedTheme;
  }

  @override
  Widget build(BuildContext context) {
    final isFrench = widget.language == FreshoLanguage.french;
    final themes = <(FreshoTheme, String, String, Color, Color)>[
      (
        FreshoTheme.classic,
        isFrench ? 'Blanc & vert' : 'White & green',
        isFrench ? 'Thème actuel' : 'Current theme',
        Colors.white,
        const Color(0xFF348A45),
      ),
      (
        FreshoTheme.darkOrange,
        isFrench ? 'Sombre, orange & vert' : 'Dark, orange & green',
        isFrench ? 'Contraste doux' : 'Soft contrast',
        const Color(0xFF202720),
        const Color(0xFFE98222),
      ),
      (
        FreshoTheme.whiteOrange,
        isFrench ? 'Blanc & orange' : 'White & orange',
        isFrench ? 'Accent orange' : 'Orange accent',
        Colors.white,
        const Color(0xFFE98222),
      ),
    ];

    return Scaffold(
      appBar: AppBar(title: Text(isFrench ? 'Préférences' : 'Preferences')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
        children: [
          SwitchListTile.adaptive(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            secondary: const Icon(Icons.notifications_active_outlined),
            title: Text(isFrench ? 'Notifications' : 'Notifications'),
            subtitle: Text(
              isFrench
                  ? 'Rappels avant la péremption des produits'
                  : 'Reminders before products expire',
            ),
            value: _notificationsEnabled,
            onChanged: widget.onNotificationsChanged == null
                ? null
                : (enabled) async {
                    setState(() => _notificationsEnabled = enabled);
                    await widget.onNotificationsChanged!(enabled);
                  },
          ),
          const SizedBox(height: 24),
          Text(
            isFrench ? 'Apparence' : 'Appearance',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          for (final theme in themes)
            Card(
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                onTap: widget.onThemeChanged == null
                    ? null
                    : () async {
                        setState(() => _selectedTheme = theme.$1);
                        await widget.onThemeChanged!(theme.$1);
                      },
                leading: Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: theme.$4,
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                  child: Icon(Icons.eco_rounded, color: theme.$5),
                ),
                title: Text(theme.$2),
                subtitle: Text(theme.$3),
                trailing: _selectedTheme == theme.$1
                    ? Icon(
                        Icons.check_circle_rounded,
                        color: Theme.of(context).colorScheme.primary,
                      )
                    : const Icon(Icons.circle_outlined),
              ),
            ),
        ],
      ),
    );
  }
}

class _LanguageSettingsScreen extends StatefulWidget {
  final FreshoLanguage language;
  final Future<void> Function(FreshoLanguage)? onLanguageChanged;

  const _LanguageSettingsScreen({
    required this.language,
    required this.onLanguageChanged,
  });

  @override
  State<_LanguageSettingsScreen> createState() =>
      _LanguageSettingsScreenState();
}

class _LanguageSettingsScreenState extends State<_LanguageSettingsScreen> {
  late FreshoLanguage _language;

  @override
  void initState() {
    super.initState();
    _language = widget.language;
  }

  @override
  Widget build(BuildContext context) {
    final isFrench = _language == FreshoLanguage.french;
    Future<void> selectLanguage(FreshoLanguage? language) async {
      if (language == null) return;
      setState(() => _language = language);
      await widget.onLanguageChanged?.call(language);
    }

    return Scaffold(
      appBar: AppBar(title: Text(isFrench ? 'Paramètres' : 'Settings')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            isFrench ? 'Langue de l’application' : 'App language',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 10),
          RadioGroup<FreshoLanguage>(
            groupValue: _language,
            onChanged: selectLanguage,
            child: Column(
              children: [
                RadioListTile<FreshoLanguage>(
                  title: const Text('Français'),
                  value: FreshoLanguage.french,
                ),
                RadioListTile<FreshoLanguage>(
                  title: const Text('English'),
                  value: FreshoLanguage.english,
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            isFrench
                ? 'Les libellés du profil et de la navigation suivent cette préférence.'
                : 'Profile and navigation labels follow this preference.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _SupportScreen extends StatelessWidget {
  final FreshoLanguage language;

  const _SupportScreen({required this.language});

  Future<void> _contactSupport(BuildContext context) async {
    final uri = Uri(
      scheme: 'mailto',
      path: 'fr@fresho.app',
      queryParameters: {
        'subject': language == FreshoLanguage.french
            ? 'Aide Fresho'
            : 'Fresho support',
      },
    );
    try {
      final launched = await launchUrl(uri);
      if (!launched && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              language == FreshoLanguage.french
                  ? 'Aucune application e-mail disponible.'
                  : 'No email app is available.',
            ),
          ),
        );
      }
    } on PlatformException catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            language == FreshoLanguage.french
                ? 'Impossible d’ouvrir votre application e-mail : ${error.message ?? error.code}'
                : 'Could not open your email app: ${error.message ?? error.code}',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final isFrench = language == FreshoLanguage.french;
    return Scaffold(
      appBar: AppBar(
        title: Text(isFrench ? 'Aide et support' : 'Help and support'),
      ),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.support_agent_rounded,
              size: 54,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(height: 18),
            Text(
              isFrench ? 'Besoin d’un coup de main ?' : 'Need a hand?',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            Text(
              isFrench
                  ? 'Écrivez à notre équipe, nous serons heureux de vous aider.'
                  : 'Send our team a message and we will be happy to help.',
            ),
            const SizedBox(height: 18),
            SelectableText('fr@fresho.app'),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: () => _contactSupport(context),
              icon: const Icon(Icons.mail_outline_rounded),
              label: Text(isFrench ? 'Contacter Fresho' : 'Contact Fresho'),
            ),
          ],
        ),
      ),
    );
  }
}

void _openProfileArticle(BuildContext context, Widget page) {
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
}

class _ProfileRow extends StatelessWidget {
  final String title;
  final String? subtitle;
  final IconData icon;
  final VoidCallback? onTap;

  const _ProfileRow({
    required this.title,
    required this.icon,
    this.subtitle,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: _neonSurface,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
            child: Row(
              children: [
                Icon(icon, color: const Color(0xFF348A45)),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF18251C),
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 3),
                        Text(
                          subtitle!,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF66736A),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right, color: Color(0xFF66736A)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ProfileArticleScreen extends StatelessWidget {
  final String title;
  final String introduction;
  final List<_ProfileArticleSection> sections;

  const _ProfileArticleScreen({
    required this.title,
    required this.introduction,
    required this.sections,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(22, 12, 22, 32),
          children: [
            Text(
              introduction,
              style: const TextStyle(
                fontSize: 15,
                height: 1.55,
                color: Color(0xFF46534A),
              ),
            ),
            const SizedBox(height: 20),
            ...sections.map(
              (section) => Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: _neonSurface,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: _neonBorder),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        section.title,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: _neonText,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        section.body,
                        style: const TextStyle(
                          fontSize: 14,
                          height: 1.55,
                          color: Color(0xFF46534A),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProfileArticleSection {
  final String title;
  final String body;

  const _ProfileArticleSection({required this.title, required this.body});
}

class _ColdChainScreen extends StatelessWidget {
  const _ColdChainScreen();

  @override
  Widget build(BuildContext context) {
    return const _ProfileArticleScreen(
      title: 'La chaîne du froid',
      introduction:
          'La chaîne du froid est l’ensemble des étapes logistiques et de stockage qui maintiennent les aliments réfrigérés ou surgelés à une température basse et constante, de leur production jusqu’à votre assiette. Elle ralentit le développement des bactéries et contribue à la sécurité des aliments.',
      sections: [
        _ProfileArticleSection(
          title: '1. Pourquoi est-elle importante ?',
          body:
              'Le froid ne détruit pas toutes les bactéries : au réfrigérateur, il ralentit leur multiplication et la congélation la bloque temporairement. Si la température remonte, certaines bactéries peuvent recommencer à se multiplier. Respectez toujours les indications de conservation inscrites sur l’emballage.',
        ),
        _ProfileArticleSection(
          title: '2. Repères de température',
          body:
              '• Surgelés : environ -18 °C ou moins.\n• Aliments très périssables (viandes fraîches, poissons, plats cuisinés) : généralement entre 0 °C et +4 °C.\n• Certains produits laitiers et produits préparés : suivez la température indiquée sur leur emballage, souvent entre +4 °C et +8 °C.\nLes températures recommandées peuvent varier selon les aliments et les règles locales.',
        ),
        _ProfileArticleSection(
          title: '3. Les bons réflexes',
          body:
              '• Au supermarché, prenez les produits réfrigérés et surgelés en dernier.\n• Transportez-les dans un sac isotherme ; utilisez des pains de glace si le trajet se prolonge.\n• Rangez-les rapidement au réfrigérateur ou au congélateur en arrivant.\n• Vérifiez régulièrement la température du réfrigérateur et évitez de le surcharger pour laisser circuler l’air.',
        ),
        _ProfileArticleSection(
          title: 'Règle importante pour les surgelés',
          body:
              'Ne recongelez pas un produit complètement décongelé. Suivez les consignes de l’emballage et les recommandations officielles : selon le produit et la durée de décongélation, il peut devoir être cuit rapidement ou jeté.',
        ),
      ],
    );
  }
}

class _HealthyEatingScreen extends StatelessWidget {
  const _HealthyEatingScreen();

  @override
  Widget build(BuildContext context) {
    return const _ProfileArticleScreen(
      title: 'Les trois principes d’une alimentation saine',
      introduction:
          'Une alimentation saine repose sur la variété, l’équilibre et la modération. Ces repères généraux s’inscrivent dans les recommandations de santé publique.',
      sections: [
        _ProfileArticleSection(
          title: '1. Variété et diversité',
          body:
              'Mangez des aliments de différentes familles pour bénéficier d’un ensemble de nutriments : protéines, glucides, lipides, vitamines et minéraux. Faites une place importante aux fruits, aux légumes et aux aliments riches en fibres.',
        ),
        _ProfileArticleSection(
          title: '2. Équilibre',
          body:
              'Recherchez des proportions adaptées entre les différents nutriments, sans excès ni carence. Privilégiez les aliments peu transformés et limitez les apports élevés en graisses saturées, en sucres libres et en sel.',
        ),
        _ProfileArticleSection(
          title: '3. Modération',
          body:
              'Adaptez les portions à vos besoins et à votre activité. Limitez les produits très transformés et les excès répétés, tout en gardant une alimentation variée et agréable.',
        ),
        _ProfileArticleSection(
          title: 'Pour aller plus loin',
          body:
              'Ces principes sont des repères généraux et ne remplacent pas un conseil médical ou nutritionnel personnalisé. Consultez les recommandations du Ministère de la Santé, de l’OMS ou de la FAO.',
        ),
      ],
    );
  }
}

class _GoodFoodPillarsScreen extends StatelessWidget {
  const _GoodFoodPillarsScreen();

  @override
  Widget build(BuildContext context) {
    return const _ProfileArticleScreen(
      title: 'Les piliers essentiels d’un bon aliment',
      introduction:
          'Un aliment de qualité ne se résume pas à un seul critère. Pour faire un choix adapté, pensez à sa sécurité, à sa valeur nutritionnelle, à sa qualité et à sa place dans votre alimentation.',
      sections: [
        _ProfileArticleSection(
          title: 'Sécurité et conservation',
          body:
              'Choisissez un produit dont l’emballage est intact, vérifiez les dates et respectez les conditions de conservation et de préparation indiquées.',
        ),
        _ProfileArticleSection(
          title: 'Valeur nutritionnelle',
          body:
              'Variez les aliments et privilégiez, au quotidien, les fruits, les légumes, les légumineuses et les aliments peu transformés. Tenez compte de la composition et des portions.',
        ),
        _ProfileArticleSection(
          title: 'Qualité et fraîcheur',
          body:
              'La fraîcheur, le goût et la texture participent au plaisir de manger. Les produits de saison peuvent aussi apporter variété et diversité aux repas.',
        ),
        _ProfileArticleSection(
          title: 'Durabilité et choix éclairé',
          body:
              'Quand c’est possible, considérez l’origine, la saisonnalité, le mode de production et la quantité d’emballage. Le meilleur choix dépend aussi de vos besoins, de votre budget et de vos habitudes.',
        ),
      ],
    );
  }
}
