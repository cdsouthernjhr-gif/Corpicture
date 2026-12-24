import 'format.dart';

/// Where a job runs. The names are stored in the database and in project files.
enum ProcessingLocation {
  localAndroid('LOCAL_ANDROID', 'This Android device'),
  localWindows('LOCAL_WINDOWS', 'Windows PC'),
  cloud('CLOUD', 'Cloud');

  const ProcessingLocation(this.id, this.label);
  final String id, label;
  static ProcessingLocation? byId(String? id) => values.where((v) => v.id == id).firstOrNull;
}

String jobTitle(Json job) {
  final params = job['params'] as Map? ?? const {};
  return switch (job['type']) {
    'photo_repair' => 'Repair damage',
    'photo_colorize' => 'Add color',
    'photo_tint' => 'Change colors',
    'photo_film' => 'Restore film',
    'photo_face' => 'Restore faces',
    'photo_edit' => 'Edit',
    'video_scenes' => 'Find scenes',
    'video_preview' => 'Preview a frame',
    'video_restore' => 'Restore video',
    'audio_preview' => 'Preview sound',
    'audio_restore' => 'Restore sound',
    'photo_upscale' when params['width'] != null || params['height'] != null =>
      'Resize to ${params['width'] ?? 'any'} × ${params['height'] ?? 'any'}',
    'photo_upscale' => params['scale'] == 1 ? 'Clean' : 'Upscale ${params['scale'] ?? ''}x',
    _ => '${job['type']}',
  };
}
