import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class BackupFileService {
  Future<File> writeBackupJson(String jsonContent, {Directory? directory}) async {
    final dir = directory ?? await getApplicationDocumentsDirectory();
    final backupDir = Directory(p.join(dir.path, 'InventoryOS_Backups'));
    if (!await backupDir.exists()) {
      await backupDir.create(recursive: true);
    }
    final ts = DateTime.now()
        .toUtc()
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-');
    final file = File(p.join(backupDir.path, 'inventoryos_backup_$ts.json'));
    await file.writeAsString(jsonContent);
    return file;
  }

  Future<String> readBackupJson(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw FileSystemException('Backup file does not exist', filePath);
    }
    return file.readAsString();
  }
}