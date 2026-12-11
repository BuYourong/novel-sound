import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

// Opt-in real libmpv decode with synthetic media and no audio device.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final source = Platform.environment['FQAPP_TEST_MEDIA'];
  test(
    'desktop libmpv decodes, pauses, seeks and releases synthetic media',
    () async {
      final sw = Stopwatch()..start();
      void stage(String label) =>
          print('[desktop_media_playback +${sw.elapsedMilliseconds}ms] $label');

      final libmpvPath = Platform.environment['LIBMPV_LIBRARY_PATH'];
      stage('init start (libmpv=$libmpvPath, source=$source)');
      MediaKit.ensureInitialized(libmpv: libmpvPath);
      stage('MediaKit.ensureInitialized done');
      final player = Player(
        configuration: const PlayerConfiguration(
          vo: 'null',
          logLevel: MPVLogLevel.warn,
        ),
      );
      stage('Player created');
      final errors = <String>[];
      final errorSub = player.stream.error.listen((e) {
        errors.add(e);
        stage('mpv error: $e');
      });
      final logSub = player.stream.log.listen((log) {
        stage('mpv log [${log.level}] ${log.prefix}: ${log.text}');
      });
      try {
        await (player.platform as NativePlayer).setProperty('ao', 'null');
        stage('setProperty ao=null done');
        await player.open(Media(source!), play: false);
        stage('open done (duration=${player.state.duration})');
        if (player.state.duration <= Duration.zero) {
          await player.stream.duration
              .firstWhere((d) => d > Duration.zero)
              .timeout(const Duration(seconds: 15));
        }
        stage('duration ready (${player.state.duration})');
        expect(player.state.duration, greaterThan(Duration.zero));
        await player.play();
        stage('play called (pos=${player.state.position})');
        if (player.state.position.inMilliseconds < 200) {
          await player.stream.position
              .firstWhere((p) => p.inMilliseconds >= 200)
              .timeout(const Duration(seconds: 15));
        }
        stage('position >= 200ms (${player.state.position})');
        await player.pause();
        stage('pause done (playing=${player.state.playing})');
        expect(player.state.playing, isFalse);
        await player.seek(const Duration(milliseconds: 500));
        stage('seek 500ms done (pos=${player.state.position})');
        await player.setRate(1.25);
        stage('setRate 1.25 done');
        await player.play();
        stage('resume play called (completed=${player.state.completed})');
        if (!player.state.completed) {
          await player.stream.completed
              .firstWhere((done) => done)
              .timeout(const Duration(seconds: 15));
        }
        stage('completed (pos=${player.state.position}, errors=$errors)');
        expect(errors, isEmpty);
      } finally {
        await errorSub.cancel();
        await logSub.cancel();
        await player.dispose();
        stage('dispose done');
      }
    },
    skip: source == null
        ? 'Set FQAPP_TEST_MEDIA to a synthetic local/loopback clip'
        : false,
  );
}
