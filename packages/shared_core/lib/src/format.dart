typedef Json = Map<String, dynamic>;

String fileName(String path) => path.split(RegExp(r'[\\/]')).last;

String shortTime(num seconds) => seconds < 90
    ? '${seconds.round()} s'
    : seconds < 5400
    ? '${(seconds / 60).round()} min'
    : '${(seconds / 3600).toStringAsFixed(1)} h';

String longTime(num seconds) => seconds < 1 ? '1 s' : shortTime(seconds);

String fileSize(num bytes) => bytes < 1e6
    ? '${(bytes / 1e3).ceil()} KB'
    : bytes < 1e9
    ? '${(bytes / 1e6).toStringAsFixed(bytes < 1e7 ? 1 : 0)} MB'
    : '${(bytes / 1e9).toStringAsFixed(1)} GB';
