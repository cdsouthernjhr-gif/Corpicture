import 'package:shared_core/shared_core.dart';
import 'package:test/test.dart';

const _pc = {'id': 'aa', 'name': 'STUDIO-PC'};
const _free = {
  'problem': null, 'seconds': null, 'basis': null, 'ram_bytes': 1e9, 'ram_free_bytes': 9e9, //
  'disk_free_bytes': 1e11, 'cpu_percent': 5.0, 'waiting': 0,
};

Json phone([Json change = const {}]) => {
  'api': 34, 'abi': 'arm64-v8a', 'ram_bytes': 8e9, 'ram_free_bytes': 3e9, 'ram_threshold_bytes': 2e8, //
  'disk_free_bytes': 5e10, 'battery_percent': 80, 'charging': false, 'power_saver': false, 'thermal_status': 0,
  ...change,
};

Json model(int ram, {bool ready = true}) => {'name': 'M', 'ready': ready, 'bytes': 93e6, 'ram_mb': ram};

PlannedWork photo(String type, int w, int h, [Json params = const {}]) => PlannedWork(
  type: type,
  params: params,
  kind: 'photo',
  bytes: w * h ~/ 4,
  ending: '.jpg',
  width: w,
  height: h, //
);
PlannedWork sound(double seconds) => PlannedWork(
  type: 'audio_restore',
  params: const {
    'sound': {'noise': 'speech'},
  },
  kind: 'audio', //
  bytes: (seconds * 16000).round(),
  ending: '.m4a',
  seconds: seconds,
);
const video = PlannedWork(
  type: 'video_restore',
  params: {},
  kind: 'video',
  bytes: 2000000000,
  ending: '.mp4', //
  width: 1920,
  height: 1080,
  seconds: 3600,
  frames: 90000,
);

Recommendation route(
  PlannedWork w, {
  Json change = const {},
  Json? answer,
  Json? m,
  double? seconds,
  int waiting = 0,
}) => recommend([
  judgePhone(w, phone(change), model: m ?? model(250), seconds: seconds, waiting: waiting),
  if (answer != null) judgePc(w, _pc, {..._free, ...answer}),
  noCloud(),
]);

void main() {
  String? where(Recommendation r) => r.best?.location.id;
  const here = 'LOCAL_ANDROID', there = 'LOCAL_WINDOWS';
  final small = photo('photo_upscale', 1000, 800, {'scale': 2}), big = photo('photo_upscale', 6000, 4000, {'scale': 2});

  test('a small photo stays on the phone', () {
    final r = route(small, answer: {});
    expect(where(r), here);
    expect(r.reasons, contains('The file stays on this phone.'));
    expect(r.others.map((p) => p.location.id), [there, 'CLOUD']);
  });

  test('a large photo goes to the PC, and says why', () {
    final r = route(big, answer: {});
    expect(where(r), there);
    expect(r.reasons.first, contains('much time and battery'));
    expect(where(route(big)), here, reason: 'without a PC the phone still does it');
  });

  test('measured time decides', () {
    final quick = route(big, answer: {'seconds': 1500.0, 'basis': 'history'}, seconds: 100);
    expect(where(quick), here);
    expect(quick.reasons.first, startsWith('It is faster'));
    final slow = route(small, answer: {'seconds': 20.0, 'basis': 'test'}, seconds: 400);
    expect(where(slow), there);
    expect(slow.others.first.bad.last, startsWith('It takes longer'));
    expect(where(route(small, answer: {'seconds': 5.0}, seconds: 25)), here, reason: 'a few seconds do not matter');
  });

  test('a long video needs a PC', () {
    expect(where(route(video, answer: {})), there);
    final alone = route(video);
    expect(alone.best, null);
    expect(alone.others.first.blocked, contains('Windows'));
  });

  test('a short recording stays, a long one goes, a very long one must go', () {
    expect(where(route(sound(120), answer: {})), here);
    expect(where(route(sound(3600), answer: {})), there);
    expect(route(sound(4 * 3600), answer: {}).others.first.possible, false);
  });

  test('work that no place can do is not recommended', () {
    final r = route(photo('photo_face', 800, 600), answer: {'problem': 'The PC needs the GFPGAN model for this.'});
    expect(r.best, null);
    expect(r.others.map((p) => p.blocked), everyElement(isNotNull));
  });

  test('the state of the phone counts', () {
    for (final change in [
      {'battery_percent': 9},
      {'thermal_status': 4},
      {'ram_free_bytes': 3e8},
      {'disk_free_bytes': 2e8},
      {'ram_bytes': 1.6e9},
    ]) {
      expect(
        where(route(small, answer: {}, change: change)),
        there,
        reason: '$change',
      );
    }
    expect(where(route(small, answer: {}, change: {'battery_percent': 9, 'charging': true})), here);
    expect(where(route(small, answer: {}, waiting: 2)), there);
  });

  test('the state of the PC counts', () {
    expect(where(route(big, answer: {'waiting': 3})), here);
    expect(where(route(big, answer: {'error': 'The PC does not answer.'})), here);
    final model = {'problem': 'The PC needs the LaMa model for this.'};
    expect(
      where(
        route(
          photo('photo_repair', 5000, 4000),
          answer: model,
          m: {'name': 'M', 'ready': false, 'bytes': 9e7, 'ram_mb': 700},
        ),
      ),
      here,
    );
  });

  test('a model that is missing here speaks for the PC', () {
    final r = route(photo('photo_colorize', 800, 600), answer: {}, m: model(1300, ready: false));
    expect(where(r), there);
    expect(r.others.first.bad.single, contains('93 MB'));
  });

  group('the cloud', () {
    const server = {'id': 'cc', 'name': 'My server'};
    final answer = {..._free, 'cost': 0.042, 'currency': 'USD', 'seconds': 60, 'basis': 'history'};
    WorkPlace cloud([Json change = const {}]) => judgeCloud(big, server, {...answer, ...change});

    test('is not recommended while an own device can do the work, even when it is faster', () {
      final r = recommend([judgePhone(big, phone(), model: model(250), seconds: 4000), cloud()]);
      expect(where(r), here);
      expect(r.others.single.good.single, contains('faster: about 60 s plus sending'));
      expect(r.others.single.price, 'About 0.04 USD');
      expect(r.others.single.bad.first, contains('leaves your network'));
    });

    test('is recommended only when nothing else is possible, and says why', () {
      final r = recommend([judgePhone(video, phone()), judgeCloud(video, server, answer)]);
      expect((where(r), r.best!.pc), ('CLOUD', 'cc'));
      expect(r.reasons, contains('This phone: This function needs the Windows app.'));
    });

    test('says when its limit is used up or it does not answer', () {
      expect(cloud({'problem': 'The limit is used up.'}).blocked, 'The limit is used up.');
      expect(
        recommend([
          cloud({'error': 'No answer.'}),
        ]).best,
        null,
      );
      expect(cloud({'cost': null}).price, startsWith('Not known'));
    });

    test('is compared with this PC in the Windows app', () {
      final r = recommend([
        judgeThisPc(big, {..._free, 'waiting': 2}),
        cloud(),
      ]);
      expect((where(r), r.best!.pc, r.best!.sent), (there, null, false));
      expect(r.best!.bad.single, contains('(2)'));
      expect(r.reasons, contains('The file stays on this PC.'));
    });
  });

  test('the sound inside a video is not sent alone', () {
    final w = PlannedWork(
      type: 'audio_restore',
      params: const {'into_video': true},
      kind: 'video',
      bytes: 1,
      ending: '.mp4',
      seconds: 9,
    );
    expect(judgePc(w, _pc, _free).possible, false);
  });

  test('the PC is not told the name of the file', () {
    expect(small.toPlan().keys, unorderedEquals(['type', 'kind', 'ending', 'size', 'width', 'height', 'params']));
  });
}
