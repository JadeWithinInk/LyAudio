import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyaudio/steel.dart';

void main() {
  test('each brightness builds its theme once', () {
    expect(Steel(true).theme(), same(Steel(true).theme()));
    expect(Steel(false).theme(), same(Steel(false).theme()));
    expect(Steel(true).theme().brightness, Brightness.light);
    expect(Steel(false).theme().brightness, Brightness.dark);
  });

  test('level readout separates no signal, digital silence and peaks', () {
    expect(LevelMeter.readout(null), '—');
    expect(LevelMeter.readout(0), '−∞');
    expect(LevelMeter.readout(1), '0.0');
    expect(LevelMeter.readout(0.5), '-6.0');
  });

  testWidgets('level meter fills from the floor and marks warn and clip', (
    tester,
  ) async {
    final s = Steel(false);
    Future<void> show(double? peak) => tester.pumpWidget(
      MaterialApp(
        theme: s.theme(),
        home: Center(
          child: SizedBox(
            width: 200,
            child: LevelMeter(peak: peak, segments: 20),
          ),
        ),
      ),
    );
    PaintPattern bars(Map<Color, int> runs) {
      final pattern = paints;
      for (final MapEntry(key: color, value: count) in runs.entries) {
        for (var i = 0; i < count; i++) {
          pattern.rrect(color: color);
        }
      }
      return pattern;
    }

    final meter = find.descendant(
      of: find.byType(LevelMeter),
      matching: find.byType(CustomPaint),
    );
    await show(null);
    expect(meter, bars({s.high: 20}));
    await show(0.1);
    expect(meter, bars({s.cyan: 13, s.high: 7}));
    await show(1);
    expect(meter, bars({s.cyan: 16, s.warn: 3, s.ng: 1}));
  });
}
