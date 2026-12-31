import 'dart:io' as io;

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:yuri300/core/preferences/preference_keys.dart';
import 'package:yuri300/core/preferences/preferences_store.dart';

abstract class StorageLocationRepository {
  Future<String> getDefaultStorageRoot();

  Future<String?> getCustomStorageRoot();

  Future<void> setCustomStorageRoot(String? path);

  Future<String?> pickDirectory();
}

abstract interface class ExistingStorageRootLocator {
  Future<String?> getExistingStorageRoot();
}

class StorageLocationRepositoryImpl
    implements StorageLocationRepository, ExistingStorageRootLocator {
  StorageLocationRepositoryImpl({
    String androidPackageName = 'com.example.yuri300',
    PreferencesStore? preferencesStore,
  }) : _androidPackageName = androidPackageName,
       _preferencesStore = preferencesStore ?? SharedPreferencesStore();

  final String _androidPackageName;
  final PreferencesStore _preferencesStore;

  @override
  Future<String?> getExistingStorageRoot() async {
    final custom = await getCustomStorageRoot();
    if (custom != null) {
      return await io.Directory(custom).exists() ? custom : null;
    }
    final candidates = <String>[];
    if (io.Platform.isAndroid) {
      candidates.add(
        p.join(
          '/storage/emulated/0/Android/media',
          _androidPackageName,
          'Yuri300',
        ),
      );
      final external = await getExternalStorageDirectory();
      if (external != null) candidates.add(p.join(external.path, 'Yuri300'));
    }
    candidates.add(
      p.join((await getApplicationDocumentsDirectory()).path, 'Yuri300'),
    );
    for (final path in candidates) {
      if (await io.Directory(path).exists()) return path;
    }
    return null;
  }

  @override
  Future<String> getDefaultStorageRoot() async {
    if (io.Platform.isAndroid) {
      final mediaRoot = io.Directory(
        p.join(
          '/storage/emulated/0/Android/media',
          _androidPackageName,
          'Yuri300',
        ),
      );
      if (await _canPrepare(mediaRoot)) {
        return mediaRoot.path;
      }

      final external = await getExternalStorageDirectory();
      if (external != null) {
        final fallback = io.Directory(p.join(external.path, 'Yuri300'));
        if (await _canPrepare(fallback)) {
          return fallback.path;
        }
      }
    }

    final documents = await getApplicationDocumentsDirectory();
    final fallback = io.Directory(p.join(documents.path, 'Yuri300'));
    await fallback.create(recursive: true);
    return fallback.path;
  }

  @override
  Future<String?> getCustomStorageRoot() async {
    final value = (await _preferencesStore.read(
      PreferenceKeys.downloadStorageDirectory,
    ))?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  @override
  Future<void> setCustomStorageRoot(String? path) async {
    final normalized = path?.trim();
    if (normalized == null || normalized.isEmpty) {
      if (await _preferencesStore.contains(
        PreferenceKeys.downloadStorageDirectory,
      )) {
        await _preferencesStore.remove(PreferenceKeys.downloadStorageDirectory);
      }
      return;
    }
    await _preferencesStore.write(
      PreferenceKeys.downloadStorageDirectory,
      normalized,
    );
  }

  @override
  Future<String?> pickDirectory() {
    return FilePicker.getDirectoryPath();
  }

  Future<bool> _canPrepare(io.Directory directory) async {
    try {
      await directory.create(recursive: true);
      final probe = io.File(p.join(directory.path, '.write_probe'));
      await probe.writeAsString('');
      if (await probe.exists()) {
        await probe.delete();
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}
