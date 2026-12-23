/// An error with a message for the user and, when known, what to do about it.
class AppException implements Exception {
  AppException(this.message, {this.code, this.fix});
  final String message;
  final String? code, fix;
  @override
  String toString() => fix == null ? message : '$message $fix';
}
