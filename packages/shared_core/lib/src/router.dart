import 'dart:math';

import 'format.dart';
import 'jobs.dart';

/// The Smart Processing Router: compares the places that could do one piece of work and says why one is better.
/// It only compares facts it is given; it does not measure, send or start anything.

/// Functions that need more memory than phones have, or steps that exist only in the Windows app.
const pcOnly = {'photo_face', 'video_restore'};

const _mb = 1024 * 1024;

/// One piece of work and the facts of its file.
class PlannedWork {
  const PlannedWork({
    required this.type,
    required this.params,
    required this.kind,
    required this.bytes,
    required this.ending,
    this.width,
    this.height,
    this.seconds,
    this.frames,
    this.channels = 2,
  });
  final String type, kind, ending;
  final Json params;
  final int bytes;
  final int? width, height, frames;
  final double? seconds;
  final int channels;

  double get pixels => (width ?? 0) * (height ?? 0).toDouble();
  double get resultPixels {
    final scale = type == 'photo_upscale' ? (params['scale'] as num? ?? 1) : 1;
    return pixels * scale * scale;
  }

  /// The settings that change how long the work takes. Only work with the same name is compared.
  String get speedName => type == 'audio_restore' ? '$type ${(params['sound'] as Json?)?['noise'] == 'speech'}' : type;

  /// The size in units that take about the same time each. Repair and color see a small picture, so size matters little.
  double? get amount => switch (type) {
    'audio_restore' => seconds == 0 ? null : seconds,
    _ when pixels == 0 => null,
    'photo_upscale' => pixels / 1e6,
    'photo_repair' || 'photo_colorize' => 1 + pixels / 5e6,
    _ => null,
  };

  /// What a paired PC needs to judge this work. The name of the file is not part of it.
  Json toPlan() => {
    'type': type,
    'kind': kind,
    'ending': ending,
    'size': bytes,
    'width': ?width,
    'height': ?height,
    'seconds': ?seconds,
    'frames': ?frames,
    'params': params,
  };
}

/// One place with what speaks for and against it.
class WorkPlace {
  WorkPlace(this.location, this.name, {this.pc});
  final ProcessingLocation location;
  final String name;
  final String? pc; // the id of the paired PC or cloud server

  /// The file has to be sent there first.
  bool get sent => pc != null || location == ProcessingLocation.cloud;

  /// Why the work is not possible there now. Null when it is.
  String? blocked;
  final List<String> good = [], bad = [];

  /// 100 without what speaks against it.
  int score = 100;

  /// Null without a measurement. [measured]: `history` for earlier work, `test` for a short speed test.
  double? seconds;
  String? measured;
  num? ram, storage; // bytes; the storage is on this device, for a while

  /// What the cloud may cost, from the price the owner of the server has set. Null when it is not known.
  num? cost;
  String currency = '';
  String get price => switch (cost) {
    null => 'Not known. The owner of the server pays for it.',
    0 => 'Nothing',
    final c when c < 0.01 => 'Less than 0.01 $currency'.trim(),
    final c => 'About ${c.toStringAsFixed(2)} $currency'.trim(),
  };

  bool get possible => blocked == null;
  void against(int points, String why) {
    score -= points;
    bad.add(why);
  }
}

class Recommendation {
  Recommendation(this.best, this.reasons, this.others);
  final WorkPlace? best; // null when no place can do it now
  final List<String> reasons;
  final List<WorkPlace> others;
}

/// [phone]: the facts of `Device.capabilities`. [model]: `name`, `ready`, `bytes` and `ram_mb` of the AI model, null when
/// none is needed. [seconds]: how long this phone will take, if known.
WorkPlace judgePhone(PlannedWork w, Json phone, {Json? model, double? seconds, String? measured, int waiting = 0}) {
  final p = WorkPlace(ProcessingLocation.localAndroid, 'This phone')
    ..seconds = seconds
    ..measured = measured
    ..storage = w.kind == 'audio' || w.kind == 'video'
        ? (w.seconds ?? 0) * 48000 * w.channels * 8 + (w.kind == 'video' ? w.bytes : 0)
        : w.pixels * 3 + w.resultPixels * 5;
  if (model != null) p.ram = (model['ram_mb'] as num) * _mb;
  final free = phone['disk_free_bytes'] as num;
  final ram = (phone['ram_free_bytes'] as num) - (phone['ram_threshold_bytes'] as num? ?? 0);
  final minutes = (w.seconds ?? 0) / 60;
  p.blocked = switch (w.type) {
    _ when pcOnly.contains(w.type) => 'This function needs the Windows app.',
    'photo_upscale' when w.pixels > 60e6 => 'Photos up to 60 million pixels are possible on Android.',
    'photo_upscale' when w.resultPixels > 200e6 => 'Results up to 200 million pixels are possible on Android.',
    'photo_repair' when w.pixels > 24e6 => 'Repairs are possible up to 24 million pixels on Android.',
    'photo_colorize' when w.pixels > 60e6 => 'Photos up to 60 million pixels are possible on Android.',
    'audio_restore' when minutes > 180 => 'Recordings up to 3 hours are possible on Android.',
    _ when free < p.storage! + 200 * _mb =>
      'It needs about ${fileSize(p.storage!)} of free storage, and ${fileSize(free)} is free.',
    _ when p.ram != null && ram < p.ram! =>
      'It needs about ${fileSize(p.ram!)} of free memory, and ${fileSize(max(0, ram))} is free. Closing other apps can help.',
    _ => null,
  };
  if (!p.possible) return p;

  p.good.addAll(['The file stays on this phone.', 'It works without Wi-Fi.']);
  if (model != null && model['ready'] != true) {
    p.against(15, 'The AI model must be downloaded first (${fileSize(model['bytes'] as num)}).');
  }
  if (p.ram != null && (phone['ram_bytes'] as num) < p.ram! + 1500 * _mb) {
    p.against(30, 'This phone has little memory for this function.');
  }
  final battery = phone['battery_percent'] as num?, heat = phone['thermal_status'] as int? ?? 0;
  final large = switch (w.type) {
    'photo_upscale' => w.pixels > 4e6,
    'audio_restore' => minutes > 30,
    _ => w.pixels > 12e6,
  };
  final long = seconds == null ? large : seconds > 1200;
  if (battery != null && phone['charging'] != true) {
    if (battery < 15) {
      p.against(50, 'The battery is at $battery%. The work would pause until the phone is charging.');
    } else if (battery < 40 && long) {
      p.against(20, 'The battery is at $battery%, and this takes long.');
    }
  }
  if (heat >= 3) {
    p.against(40, 'The phone is too hot now. The work would wait.');
  } else if (heat == 2) {
    p.against(10, 'The phone is warm already.');
  }
  if (phone['power_saver'] == true) p.against(10, 'The power saver makes the phone slower.');
  if (phone['abi'] == 'armeabi-v7a') p.against(10, 'This phone has an older 32-bit processor.');
  if (seconds != null && seconds > 5 * 3600 && (phone['api'] as int) >= 35) {
    p.against(40, 'Android stops work in the background after six hours a day.');
  } else if (long) {
    p.against(
      20,
      seconds == null
          ? 'A large file takes much time and battery on a phone.'
          : 'The phone would be busy and warm for a long time.',
    );
  }
  if (waiting > 0) p.against(min(30, waiting * 10), 'Other work on this phone comes first ($waiting).');
  return p;
}

/// [answer]: what the PC said about this work (`/v1/plan`), or `error` when it could not be asked.
WorkPlace judgePc(PlannedWork w, Json pc, Json answer) {
  final p = WorkPlace(ProcessingLocation.localWindows, '${pc['name']}', pc: pc['id'] as String)
    ..seconds = (answer['seconds'] as num?)?.toDouble()
    ..measured = answer['basis'] as String?
    ..ram = answer['ram_bytes'] as num?
    ..storage = switch (w.kind) {
      'photo' => w.resultPixels * 3,
      'audio' => (w.seconds ?? 0) * 48000 * w.channels * 3,
      _ => (w.frames ?? 0) * w.pixels * 0.08,
    }
    ..blocked = (answer['error'] ?? answer['problem']) as String?;
  if (w.params['into_video'] == true) {
    p.blocked = 'The PC restores the pictures and the sound of a video together.';
  }
  if (!p.possible) return p;
  p.good.addAll([
    'It needs almost no battery of the phone.',
    if (answer['ram_free_bytes'] != null) 'The PC has ${fileSize(answer['ram_free_bytes'] as num)} of free memory.',
  ]);
  p.against(
    w.bytes > 500e6 ? 15 : 5,
    'The file is sent to the PC first (${fileSize(w.bytes)}), inside your network only.',
  );
  final waiting = answer['waiting'] as int? ?? 0;
  if (waiting > 0) p.against(min(30, waiting * 10), 'Other work on the PC comes first ($waiting).');
  if ((answer['cpu_percent'] as num? ?? 0) > 85) p.against(10, 'The PC is busy with other programs.');
  return p;
}

/// For the Windows app: the PC itself. [answer]: what its own engine said about this work.
WorkPlace judgeThisPc(PlannedWork w, Json answer) {
  final p = judgePc(w, const {'id': '', 'name': ''}, answer);
  final here = WorkPlace(ProcessingLocation.localWindows, 'This PC')
    ..seconds = p.seconds
    ..measured = p.measured
    ..ram = p.ram
    ..blocked = p.blocked;
  if (!here.possible) return here;
  here.good.addAll(['The file stays on this PC.', 'It works without internet.']);
  final waiting = answer['waiting'] as int? ?? 0;
  if (waiting > 0) here.against(min(30, waiting * 10), 'Other work on this PC comes first ($waiting).');
  if ((answer['cpu_percent'] as num? ?? 0) > 85) here.against(10, 'This PC is busy with other programs.');
  return here;
}

/// [cloud]: `id` and `name` of the connected server. [answer]: what it said about this work, or `error`.
WorkPlace judgeCloud(PlannedWork w, Json cloud, Json answer) {
  final asPc = judgePc(w, {'id': '', ...cloud}, answer);
  final p = WorkPlace(ProcessingLocation.cloud, '${cloud['name']}', pc: cloud['id'] as String?)
    ..seconds = asPc.seconds
    ..measured = asPc.measured
    ..storage = asPc.storage
    ..cost = answer['cost'] as num?
    ..currency = answer['currency'] as String? ?? ''
    ..blocked = w.params['into_video'] == true
        ? 'The cloud restores the pictures and the sound of a video together.'
        : asPc.blocked;
  if (!p.possible) return p;
  p.against(30, 'The file leaves your network and goes over the internet (${fileSize(w.bytes)}).');
  final waiting = answer['waiting'] as int? ?? 0;
  if (waiting > 0) p.against(min(30, waiting * 10), 'Other work in the cloud comes first ($waiting).');
  return p;
}

/// Listed without a connection too, so that the user sees that nothing goes there.
WorkPlace noCloud() =>
    WorkPlace(ProcessingLocation.cloud, 'Cloud')..blocked = 'Not connected. Your files are never sent to the internet.';

Recommendation recommend(List<WorkPlace> places) {
  final possible = places.where((p) => p.possible && p.location != ProcessingLocation.cloud).toList();
  final timed = possible.where((p) => p.seconds != null).toList();
  String? faster;
  if (timed.length > 1) {
    final least = timed.map((p) => p.seconds!).reduce(min);
    for (final p in timed) {
      final more = p.seconds! / max(1, least);
      if (p.seconds! - least < 30 || more < 1.2) continue;
      p.against(
        min(45, (15 * log(more) / ln2).round()),
        'It takes longer: about ${longTime(p.seconds!)} instead of ${longTime(least)}.',
      );
      faster ??= 'It is faster: about ${longTime(least)} instead of ${longTime(p.seconds!)}.';
    }
  }
  final cloud = places.where((p) => p.possible && p.location == ProcessingLocation.cloud).firstOrNull;
  if (possible.isEmpty) {
    if (cloud == null) return Recommendation(null, const [], places);
    // The cloud costs privacy and maybe money, so it is only the answer when no device of the user can do the work.
    return Recommendation(cloud, [
      'None of your own devices can do this now.',
      for (final p in places.where((p) => p != cloud)) '${p.name}: ${p.blocked}',
    ], places.where((p) => p != cloud).toList());
  }
  final least = timed.isEmpty ? null : timed.map((p) => p.seconds!).reduce(min);
  if (cloud?.seconds case final there? when least != null && least - there >= 30 && least / max(1, there) >= 1.2) {
    cloud!.good.add('It could be faster: about ${longTime(there)} plus sending, instead of ${longTime(least)}.');
  }
  // The first of equals wins, and the phone is first: nothing has to be sent.
  final best = possible.reduce((a, b) => b.score > a.score ? b : a);
  final others = places.where((p) => p != best).toList();
  final phone = others.where((p) => p.location == ProcessingLocation.localAndroid).firstOrNull;
  final slowest = timed.contains(best) && best.seconds == timed.map((p) => p.seconds!).reduce(min);
  return Recommendation(best, [
    if (possible.length == 1 && cloud == null) 'It is the only place that can do this now.',
    if (slowest) ?faster,
    if (phone != null && !phone.possible) 'On this phone: ${phone.blocked}',
    if (phone != null && phone.possible)
      for (final b in phone.bad.where((b) => !b.startsWith('It takes longer')).take(2)) 'On this phone: $b',
    ...best.good,
  ], others);
}
