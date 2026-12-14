import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fresho_app/main.dart';

String _testDate(int daysFromToday) {
  final date = DateTime.now().add(Duration(days: daysFromToday));
  return '${date.day}/${date.month}/${date.year}';
}

FridgeProduct _testProduct({
  required int id,
  required String name,
  required String category,
  required int expiresInDays,
}) {
  return FridgeProduct(
    notificationId: id,
    name: name,
    category: category,
    addedDate: _testDate(-2),
    expirationDate: _testDate(expiresInDays),
  );
}

List<FridgeProduct> _testProducts() => [
  _testProduct(
    id: 1,
    name: 'Lait demi-écrémé',
    category: 'Produits laitiers',
    expiresInDays: 10,
  ),
  _testProduct(
    id: 2,
    name: 'Viande hachée',
    category: 'Viandes',
    expiresInDays: 2,
  ),
  _testProduct(
    id: 3,
    name: 'Tomates',
    category: 'Fruits & légumes',
    expiresInDays: 4,
  ),
  _testProduct(
    id: 4,
    name: 'Salade verte',
    category: 'Fruits & légumes',
    expiresInDays: 1,
  ),
  _testProduct(id: 5, name: 'Fromage', category: 'Fromages', expiresInDays: 12),
];

void main() {
  test('saved products retain barcode metadata and load legacy records', () {
    const product = FridgeProduct(
      notificationId: 7,
      name: 'Yaourt nature',
      brand: 'Fresho',
      category: '🥛 Produits laitiers',
      addedDate: '01/10/2026',
      expirationDate: '10/10/2026',
      imageUrl: 'https://example.com/yaourt.jpg',
    );

    final restored = FridgeProduct.fromJson(product.toJson());
    expect(restored.brand, 'Fresho');
    expect(restored.imageUrl, 'https://example.com/yaourt.jpg');

    final legacy = FridgeProduct.fromJson({
      'notificationId': 8,
      'name': 'Ancien produit',
      'category': 'Autre',
      'addedDate': '01/10/2026',
      'expirationDate': '10/10/2026',
    });
    expect(legacy.brand, isEmpty);
    expect(legacy.imageUrl, isNull);
  });

  testWidgets('first launch presents onboarding and remembers completion', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1080, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const FreshoApp());
    await tester.pumpAndSettle();

    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).title,
      'Fresh App',
    );
    expect(find.text('Ton frigo,\nanti gaspi'), findsOneWidget);
    expect(find.text('Commencer'), findsOneWidget);
    expect(find.byType(FreshoBottomBar), findsNothing);

    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-start')));
    await tester.pumpAndSettle();
    expect(find.text('Scanne tes produits'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-next')));
    await tester.pumpAndSettle();
    expect(find.text('Suis leur fraîcheur'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-next')));
    await tester.pumpAndSettle();
    expect(find.text('Cuisine avec ce qui expire bientôt'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-next')));
    await tester.pumpAndSettle();
    expect(find.text('Créons ton profil'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('fresho-profile-name')),
      'Alex',
    );
    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-next')));
    await tester.pumpAndSettle();
    expect(find.text('Comment s’appelle ton frigo ?'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('fresho-fridge-suggestion-Le Frigo gourmand')),
    );
    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-next')));
    await tester.pumpAndSettle();
    expect(find.text('Ton profil alimentaire'), findsOneWidget);
    await tester.tap(find.text('Végétalien / Végan'));
    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-next')));
    await tester.pumpAndSettle();

    expect(find.text('Enregistrons ton premier produit'), findsOneWidget);
    expect(find.text('Ajouter au frigo'), findsOneWidget);
    expect(find.byType(FreshoBottomBar), findsNothing);
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('🥛 Produits laitiers').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Nom du produit'),
      'Mon premier lait',
    );
    expect(find.text('Scanner la date avec la caméra'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextFormField, 'Date d’expiration'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Ajouter au frigo'));
    await tester.tap(find.text('Ajouter au frigo'));
    await tester.pumpAndSettle();
    expect(find.byType(FreshoBottomBar), findsOneWidget);

    expect(
      (await SharedPreferences.getInstance()).getBool(
        'fresho_onboarding_completed',
      ),
      isTrue,
    );
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('fresho_profile_name'), 'Alex');
    expect(preferences.getString('fresho_fridge_name'), 'Le Frigo gourmand');
    expect(preferences.getString('fresho_diet_profile'), 'Végétalien / Végan');
    expect(preferences.getBool('fresho_first_product_added'), isTrue);
    expect(
      preferences.getString('fresho_fridge_products'),
      contains('Mon premier lait'),
    );

    tester.widget<FreshoBottomBar>(find.byType(FreshoBottomBar)).onTap(3);
    await tester.pumpAndSettle();
    expect(find.text('27 idées de plats'), findsOneWidget);
    tester.widget<FreshoBottomBar>(find.byType(FreshoBottomBar)).onTap(0);
    await tester.pumpAndSettle();
    expect(find.text('Salut Alex 👋'), findsOneWidget);
    expect(find.text('Le Frigo gourmand'), findsOneWidget);
    expect(find.text('1 produit enregistré'), findsOneWidget);
    expect(find.textContaining('dans Le Frigo gourmand'), findsNothing);
    expect(find.byKey(const ValueKey('fresho-home-logo')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('fresho-home-logo'))),
      const Size(44, 44),
    );
    expect(find.byType(FreshoBottomBar), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(const FreshoApp());
    await tester.pumpAndSettle();
    expect(find.text('Ton frigo,\nanti gaspi'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-start')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Alex'), findsOneWidget);
    expect(find.text('Commencer'), findsNothing);
    expect(find.text('Scanne tes produits'), findsNothing);
  });

  testWidgets('onboarding slides can be skipped', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1080, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const FreshoApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-start')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-skip')));
    await tester.pumpAndSettle();

    expect(find.text('Créons ton profil'), findsOneWidget);
    expect(find.text('Enregistrons ton premier produit'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-next')));
    await tester.pumpAndSettle();
    expect(
      find.text('Entre ton prénom ou ton pseudo pour continuer.'),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const ValueKey('fresho-profile-name')),
      'Sam',
    );
    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-next')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-next')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-next')));
    await tester.pumpAndSettle();
    expect(find.text('Enregistrons ton premier produit'), findsOneWidget);
    expect(
      find.widgetWithText(TextFormField, 'Nom du produit'),
      findsOneWidget,
    );
    expect(
      (await SharedPreferences.getInstance()).getBool(
        'fresho_onboarding_completed',
      ),
      isTrue,
    );

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(const FreshoApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-start')));
    await tester.pumpAndSettle();
    expect(find.text('Enregistrons ton premier produit'), findsOneWidget);
    expect(
      (await SharedPreferences.getInstance()).getBool(
        'fresho_first_product_added',
      ),
      isFalse,
    );
  });

  testWidgets('products remain available after reopening the app', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1080, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        home: FreshoNavigationShell(notificationsEnabled: false),
      ),
    );
    await tester.pumpAndSettle();
    tester.widget<FreshoBottomBar>(find.byType(FreshoBottomBar)).onTap(2);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ajouter manuellement'));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('🥛 Produits laitiers').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Nom du produit'),
      'Lait test',
    );
    await tester.tap(find.widgetWithText(TextFormField, 'Date d’expiration'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Ajouter au frigo'));
    await tester.tap(find.text('Ajouter au frigo'));
    await tester.pumpAndSettle();

    final preferences = await SharedPreferences.getInstance();
    expect(
      preferences.getString('fresho_fridge_products'),
      contains('Lait test'),
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: FreshoNavigationShell(notificationsEnabled: false),
      ),
    );
    await tester.pumpAndSettle();
    tester.widget<FreshoBottomBar>(find.byType(FreshoBottomBar)).onTap(1);
    await tester.pumpAndSettle();
    expect(find.text('Lait test'), findsOneWidget);
  });

  testWidgets('preferences control notifications, themes and language', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'fresho_onboarding_completed': true,
    });
    tester.view.physicalSize = const Size(1080, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const FreshoApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('fresho-onboarding-start')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Profil'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Préférences'));
    await tester.tap(find.text('Préférences'));
    await tester.pumpAndSettle();

    expect(find.text('Catégories'), findsNothing);
    expect(find.text('Notifications'), findsOneWidget);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
    expect(
      (await SharedPreferences.getInstance()).getBool(
        'fresho_notifications_enabled',
      ),
      isFalse,
    );

    await tester.tap(find.text('Sombre, orange & vert'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).theme!.brightness,
      Brightness.dark,
    );
    expect(
      (await SharedPreferences.getInstance()).getString('fresho_theme'),
      'darkOrange',
    );

    Navigator.of(tester.element(find.text('Préférences'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paramètres'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    expect(
      (await SharedPreferences.getInstance()).getString('fresho_language'),
      'english',
    );
    Navigator.of(tester.element(find.text('English'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('My profile'), findsOneWidget);
    expect(find.text('My fridge'), findsOneWidget);
    expect(find.text('Home'), findsOneWidget);

    await tester.ensureVisible(find.text('Help and support'));
    await tester.tap(find.text('Help and support'));
    await tester.pumpAndSettle();
    expect(find.text('fr@fresho.app'), findsOneWidget);
    expect(find.text('Contact Fresho'), findsOneWidget);
  });

  testWidgets('profile opens the fridge and food information pages', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var openedFridge = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProfileScreen(
            productCount: 8,
            onFridgePressed: () => openedFridge = true,
          ),
        ),
      ),
    );

    expect(find.text('Pseudo du frigo'), findsOneWidget);
    expect(find.text('Fresho Kitchen'), findsOneWidget);
    expect(find.byIcon(Icons.person_rounded), findsOneWidget);
    expect(find.text('8 produits à consulter'), findsOneWidget);
    await tester.tap(find.text('Mon frigo'));
    expect(openedFridge, isTrue);

    await tester.tap(find.text('La chaîne du froid'));
    await tester.pumpAndSettle();
    expect(find.text('La chaîne du froid'), findsOneWidget);
    expect(find.text('1. Pourquoi est-elle importante ?'), findsOneWidget);
    expect(find.text('2. Repères de température'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Les trois principes d’une alimentation saine'));
    await tester.pumpAndSettle();
    expect(find.text('1. Variété et diversité'), findsOneWidget);
    expect(find.text('2. Équilibre'), findsOneWidget);
    expect(find.text('3. Modération'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Les piliers essentiels d’un bon aliment'));
    await tester.pumpAndSettle();
    expect(find.text('Sécurité et conservation'), findsOneWidget);
    expect(find.text('Valeur nutritionnelle'), findsOneWidget);
    expect(find.text('Durabilité et choix éclairé'), findsOneWidget);
  });

  testWidgets('expiry guidance differentiates reached and passed dates', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Future<void> showProductWithDaysLeft(int daysLeft) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ProductDetailsScreen(
            productName: 'Produit test',
            photoIcon: '🥫',
            brand: '',
            category: 'Épicerie',
            expirationDate: '17/10/2026',
            addedDate: '01/10/2026',
            daysLeft: daysLeft,
            progressValue: 0,
          ),
        ),
      );
    }

    await showProductWithDaysLeft(0);
    expect(find.text('Date de péremption atteinte'), findsOneWidget);
    expect(find.text('Que faire ?'), findsOneWidget);
    expect(
      find.textContaining('DLC — « À consommer jusqu’au… »'),
      findsOneWidget,
    );
    expect(
      find.textContaining('DDM — « À consommer de préférence avant… »'),
      findsOneWidget,
    );

    await showProductWithDaysLeft(-2);
    expect(find.text('Date de péremption dépassée'), findsOneWidget);
    expect(find.text('Expiré'), findsNothing);
    expect(
      find.textContaining('Date de péremption dépassée depuis 2 jours.'),
      findsOneWidget,
    );
  });

  testWidgets('recipes can be filtered by diet with exclusions explained', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: RecipesScreen())),
    );

    await tester.tap(find.text('Végétalien / Végan'));
    await tester.pumpAndSettle();

    expect(find.text('Végétalien / Végan'), findsOneWidget);
    expect(
      find.text(
        'Ingrédients exclus : Viandes, poissons, œufs, produits laitiers et miel.',
      ),
      findsOneWidget,
    );
    expect(find.text('27 idées de plats'), findsOneWidget);
    expect(find.text('Curry de pois chiches'), findsOneWidget);
    expect(find.text('Poulet rôti au citron'), findsNothing);
    expect(find.text('108 idées de plats'), findsNothing);
  });

  testWidgets('recipes tab contains at least 100 varied dishes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: RecipesScreen())),
    );

    expect(find.text('108 idées de plats'), findsOneWidget);
    await tester.tap(find.text('Préparation').first);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Faites cuire les pâtes al dente'),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(
      find.text('Soupe miso aux nouilles'),
      800,
      scrollable: find
          .descendant(
            of: find.byKey(const ValueKey('fresho-recipes-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('Soupe miso aux nouilles'), findsOneWidget);
    await tester.tap(find.text('Préparation').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Délayez le miso'), findsOneWidget);
  });

  testWidgets('recipes list uses the available body above bottom navigation', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: const RecipesScreen(),
          bottomNavigationBar: FreshoBottomBar(selectedIndex: 3, onTap: (_) {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final recipeScrollView = find.descendant(
      of: find.byKey(const ValueKey('fresho-recipes-scroll')),
      matching: find.byType(Scrollable),
    );
    expect(tester.getSize(recipeScrollView.first).height, greaterThan(500));
  });

  testWidgets('selecting a product opens its details and recipe ideas', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProductsScreen(
            addedProducts: [
              _testProduct(
                id: 2,
                name: 'Viande hachée',
                category: 'Viandes',
                expiresInDays: 2,
              ),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.text('Viande hachée'));
    await tester.pumpAndSettle();

    expect(find.text('Catégorie : Viandes'), findsNWidgets(2));
    expect(find.text('Date d’expiration'), findsOneWidget);
    expect(find.text('Ajouté le'), findsOneWidget);
    expect(find.text('Idées de recettes'), findsOneWidget);
    expect(
      find.text('Poêlée maison avec Viande hachée et légumes de saison'),
      findsOneWidget,
    );
  });

  testWidgets('upcoming products only include expirations under 10 days', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    String expirationAfter(int days) {
      final date = DateTime.now().add(Duration(days: days));
      return '${date.day}/${date.month}/${date.year}';
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DashboardScreen(
            addedProducts: [
              (
                name: 'Yaourt test',
                brand: '',
                category: 'Autre',
                addedDate: '17/10/2026',
                expirationDate: expirationAfter(9),
                imagePath: null,
                imageUrl: null,
              ),
              (
                name: 'Conserve test',
                brand: '',
                category: 'Autre',
                addedDate: '17/10/2026',
                expirationDate: expirationAfter(10),
                imagePath: null,
                imageUrl: null,
              ),
              (
                name: 'Produit expiré',
                brand: '',
                category: 'Autre',
                addedDate: '17/10/2026',
                expirationDate: expirationAfter(-1),
                imagePath: null,
                imageUrl: null,
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('Yaourt test'), findsOneWidget);
    expect(find.text('Expire dans 9 jours'), findsOneWidget);
    expect(find.text('Conserve test'), findsNothing);
    expect(find.text('Expire dans 10 jours'), findsNothing);
    expect(find.text('Produit expiré'), findsNothing);
    expect(find.text('Fromage'), findsNothing);
  });

  testWidgets('Mes produits only shows user-added products', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: ProductsScreen())),
    );

    expect(find.text('Aucun produit dans votre frigo.'), findsOneWidget);
    expect(find.text('Salade verte'), findsNothing);
    expect(find.text('Viande hachée'), findsNothing);
    expect(find.text('Tomates'), findsNothing);
    expect(find.text('Lait demi-écrémé'), findsNothing);
    expect(find.text('Fromage'), findsNothing);
  });

  testWidgets('product search filters by name and category', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ProductsScreen(addedProducts: _testProducts())),
      ),
    );

    await tester.enterText(find.byType(TextField), 'lait');
    await tester.pumpAndSettle();

    expect(find.text('Lait demi-écrémé'), findsOneWidget);
    expect(find.text('Viande hachée'), findsNothing);

    await tester.tap(find.byTooltip('Effacer la recherche'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'légumes');
    await tester.pumpAndSettle();

    expect(find.text('Tomates'), findsOneWidget);
    expect(find.text('Salade verte'), findsOneWidget);
    expect(find.text('Lait demi-écrémé'), findsNothing);
  });

  testWidgets('products can be sorted by category', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ProductsScreen(addedProducts: _testProducts())),
      ),
    );

    await tester.tap(find.byTooltip('Trier les produits'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Catégorie (A à Z)'));
    await tester.pumpAndSettle();

    expect(find.text('Fromage'), findsOneWidget);
    expect(find.text('Tomates'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Fromage')).dy,
      lessThan(tester.getTopLeft(find.text('Tomates')).dy),
    );
  });

  testWidgets('products can be sorted by closest expiration date', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ProductsScreen(addedProducts: _testProducts())),
      ),
    );

    await tester.tap(find.byTooltip('Trier les produits'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Date d’expiration (la plus proche)'));
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.text('Salade verte')).dy,
      lessThan(tester.getTopLeft(find.text('Viande hachée')).dy),
    );
  });

  testWidgets('product entry offers barcode scanning and a manual form', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: AddProductScreen())),
      ),
    );

    expect(find.text('Ajouter un produit'), findsOneWidget);
    expect(find.text('Scanner'), findsOneWidget);
    expect(find.text('Ajouter manuellement'), findsOneWidget);
    expect(find.text('Nom du produit'), findsNothing);

    await tester.tap(find.text('Ajouter manuellement'));
    await tester.pumpAndSettle();
    expect(find.text('Nom du produit'), findsOneWidget);
    expect(find.text('Date d’expiration'), findsOneWidget);
    expect(find.text('Ajouter au frigo'), findsOneWidget);
  });
}
