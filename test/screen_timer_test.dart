import 'package:flutter_test/flutter_test.dart';
import 'package:engagevexa_flutter/src/navigation/screen_timer.dart';

void main() {
  final t0 = DateTime.utc(2026, 12, 14, 10);
  DateTime at(int seconds) => t0.add(Duration(seconds: seconds));

  test('reports the previous screen with its time when a new one opens', () {
    final timer = ScreenTimer();
    expect(timer.enter('/home', at(0)), isNull);
    final left = timer.enter('/doctors', at(40));
    expect(left?.screenName, '/home');
    expect(left?.duration, const Duration(seconds: 40));
    expect(timer.currentScreen, '/doctors');
  });

  test('counts only foreground time and keeps the screen across background', () {
    final timer = ScreenTimer()..enter('/doctors', at(0));
    final part1 = timer.pause(at(15));
    expect(part1?.screenName, '/doctors');
    expect(part1?.duration, const Duration(seconds: 15));
    expect(timer.currentScreen, '/doctors');

    // Ten minutes in the background are not counted.
    timer.resume(at(615));
    final part2 = timer.enter('/home', at(625));
    expect(part2?.screenName, '/doctors');
    expect(part2?.duration, const Duration(seconds: 10));
  });

  test('a screen opened while in the background starts counting on return', () {
    final timer = ScreenTimer()..pause(at(0));
    timer.enter('/push_landing', at(5));
    expect(timer.pause(at(20)), isNull);
    timer.resume(at(30));
    expect(timer.stop(at(42))?.duration, const Duration(seconds: 12));
  });

  test('stop reports and forgets the screen; nothing to report without time', () {
    final timer = ScreenTimer()..enter('/home', at(0));
    expect(timer.stop(at(0)), isNull);
    expect(timer.currentScreen, isNull);
    expect(timer.stop(at(10)), isNull);
    timer.enter('/home', at(10));
    // A clock that goes backwards never yields negative time.
    expect(timer.enter('/doctors', at(5)), isNull);
  });
}
