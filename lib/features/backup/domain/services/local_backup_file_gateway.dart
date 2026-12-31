import 'dart:typed_data';

import 'package:yuri300/features/backup/domain/models/local_backup_models.dart';

/// Platform boundary for picking and saving backup archive files.
abstract interface class LocalBackupFileGateway {
  Future<LocalBackupSavedFile?> saveBackupFile({
    required String suggestedFileName,
    required Uint8List bytes,
  });

  Future<LocalBackupPickedFile?> pickBackupFile();
}
