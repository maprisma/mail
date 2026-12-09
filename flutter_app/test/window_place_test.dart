import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/process.dart';
import 'package:maprisma_core_kit/testing.dart';
import 'package:maprisma_ui/window.dart';

void main() {
  const clients = '[{"pid": 7, "floating": true, "fullscreen": 0, "at": [2860, 42], "size": [560, 700]},'
      '{"pid": 8, "floating": false, "fullscreen": 0, "at": [0, 0], "size": [10, 10]}]';
  const monitors = '[{"x": 0, "y": 0, "width": 3840, "height": 2160, "scale": 2.0}]';
  const hypr = {'XDG_CURRENT_DESKTOP': 'Hyprland'};

  test('places from hyprctl and the settings; a place must stay on a screen', () {
    expect(hyprPosition(clients, 7), (2860, 42));
    expect(hyprPosition(clients, 8), isNull); // tiled
    expect(hyprPosition(clients, 9), isNull);
    expect(parseWindowPosition([-20, 42]), (-20, 42));
    expect(parseWindowPosition([1.5, 2]), isNull);
    expect(parseWindowPosition('x'), isNull);
    expect(onAMonitor(monitors, (1300, 42), (560, 700)), isTrue);
    expect(onAMonitor(monitors, (2000, 42), (560, 700)), isFalse); // past the 1920 px logical width
    expect(onAMonitor('nonsense', (0, 0), (560, 700)), isFalse);
  });

  test('a moved window is saved once; shown again it is moved back; only on Hyprland, never in tests', () async {
    var now = '[{"pid": 7, "floating": true, "fullscreen": 0, "at": [100, 50], "size": [560, 700]}]';
    final run = FakeProcessRunner()
      ..onProgram('hyprctl', (FakeProcessCall call) {
        final args = call.argv.sublist(1);
        final out = args.contains('clients') ? now : args.contains('monitors') ? monitors : '';
        return RunOutput(exitCode: 0, stdout: out);
      });
    List<String> lastCall() => run.argvs.last.sublist(1);

    final saved = <(int, int)>[];
    final keeper = WindowPlaceKeeper(saved: (300, 60), save: (x, y) async => saved.add((x, y)), environment: hypr, processRunner: run, processId: 7);
    await keeper.restore();
    expect(lastCall(), ['eval', "hl.dispatch(hl.dsp.window.move({ x = 300, y = 60, window = 'pid:7' }))"]);
    await keeper.sample(); // still at 100,50 in the fake: that is where it is now
    expect(saved, [(100, 50)]);
    await keeper.sample();
    expect(saved, [(100, 50)]); // unchanged: not saved again
    now = '[{"pid": 7, "floating": false, "fullscreen": 0, "at": [0, 0], "size": [560, 700]}]';
    await keeper.sample();
    expect(saved, [(100, 50)]); // tiled: not the user's place

    expect(WindowPlaceKeeper(saved: null, save: (x, y) async {}, environment: const {'XDG_CURRENT_DESKTOP': 'KDE'}).active, isFalse);
    expect(WindowPlaceKeeper(saved: null, save: (x, y) async {}, environment: const {...hypr, 'FLUTTER_TEST': 'true'}).active, isFalse);
  });
}
