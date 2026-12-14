import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fresho_app/main.dart';

void main() {
  testWidgets('freshness card changes color at the requested thresholds', (
    tester,
  ) async {
    const cases = <(int, Color, String)>[
      (50, Color(0xFF348A45), 'Tout est sous contrôle'),
      (49, Color(0xFFE2B400), 'À surveiller dans votre frigo'),
      (30, Color(0xFFE2B400), 'À surveiller dans votre frigo'),
      (29, Color(0xFFE98222), 'À surveiller dans votre frigo'),
      (15, Color(0xFFE98222), 'À surveiller dans votre frigo'),
      (14, Color(0xFFD93434), 'À surveiller dans votre frigo'),
    ];

    for (final (percent, color, title) in cases) {
      await tester.pumpWidget(
        MaterialApp(home: DashboardScreen(freshnessPercent: percent)),
      );

      expect(find.text(title), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Container &&
              widget.decoration is BoxDecoration &&
              (widget.decoration! as BoxDecoration).border?.top.color == color,
        ),
        findsOneWidget,
        reason: 'The card at $percent% should use $color.',
      );
    }
  });
}
