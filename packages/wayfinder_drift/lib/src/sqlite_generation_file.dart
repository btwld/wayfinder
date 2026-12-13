import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

/// SQLite also opens a rollback journal beside the staging file. Its suffix
/// can cross MAX_PATH even if the database itself opens with a normal path.
Database openGenerationFile(File file, OpenMode mode) {
  final windows = Platform.isWindows;
  final path = windows ? windowsGenerationPath(file.absolute.path) : file.path;
  final immutable = mode == OpenMode.readOnly;
  return sqlite3.open(
    immutable ? immutableGenerationUri(path, windows: windows) : path,
    mode: mode,
    uri: immutable,
    vfs: windows ? 'win32-longpath' : null,
  );
}

// Extended paths require absolute, normalized backslash-separated names.
String windowsGenerationPath(String absolutePath) {
  final path = Uri.file(absolutePath, windows: true).toFilePath(windows: true);
  return path.startsWith(r'\\')
      ? r'\\?\UNC\' + path.substring(2)
      : r'\\?\' + path;
}

// A published generation never changes. Encode the extended prefix as data
// so SQLite sees the question mark as part of the filename, not the query.
String immutableGenerationUri(String path, {required bool windows}) => windows
    ? 'file:${Uri.encodeComponent(path)}?immutable=1'
    : Uri.file(path).replace(query: 'immutable=1').toString();
