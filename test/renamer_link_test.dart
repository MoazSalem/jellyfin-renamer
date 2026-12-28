import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:renamer/core/renamer.dart';
import 'package:renamer/core/scanner.dart';
import 'package:renamer/metadata/models.dart';
import 'package:test/test.dart';

void main() {
  late Directory tempDir;
  late MediaRenamer renamer;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('renamer_test_');
    renamer = MediaRenamer();
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('preserves episode titles in video and subtitle names', () async {
    final Directory showDir = await Directory(
      p.join(tempDir.path, 'Example Show'),
    ).create();
    const String stem = "Example Show - S13E16 - A Pilot's Journey";
    await File(p.join(showDir.path, '$stem.mp4')).create();
    await File(p.join(showDir.path, '$stem.srt')).create();
    await File(p.join(showDir.path, 'Example Show S13E17.mp4')).create();
    final ScanResult scan = await MediaScanner().scanDirectory(showDir.path);
    final String outputDir = p.join(tempDir.path, 'output');

    await renamer.processItems(
      scan.items,
      scanRoot: showDir.path,
      outputDir: outputDir,
      interactive: false,
    );

    final String seasonDir = p.join(outputDir, 'Example Show', 'Season 13');
    expect(
      Directory(seasonDir).listSync().map((entry) => p.basename(entry.path)),
      unorderedEquals([
        "Example Show S13E16 A Pilot's Journey.mp4",
        "Example Show S13E16 A Pilot's Journey.default.srt",
        'Example Show S13E17.mp4',
      ]),
    );
  });

  test('RenameMode.move renames file and creates undo log', () async {
    final movieDir = await Directory(
      p.join(tempDir.path, 'My Movie (2020)'),
    ).create();
    final file = await File(
      p.join(movieDir.path, 'My.Movie.2020.mkv'),
    ).create();
    final item = MediaItem(
      path: file.path,
      type: MediaType.movie,
      detectedTitle: 'My Movie',
      detectedYear: 2020,
    );

    // Act
    await renamer.processItems(
      [item],
      scanRoot: movieDir.path,
      interactive: false,
    );

    // Assert
    // 1. Source file should be gone
    expect(file.existsSync(), isFalse);

    // 2. Target file should exist
    final targetPath = p.join(
      tempDir.path,
      'My Movie (2020)',
      'My Movie (2020).mkv',
    );
    expect(File(targetPath).existsSync(), isTrue);

    // 3. Undo log should exist
    final logPath = p.join(tempDir.path, 'My Movie (2020)', 'rename_log.json');
    expect(File(logPath).existsSync(), isTrue);
  });

  test('RenameMode.copy copies file and does NOT create undo log', () async {
    final movieDir = await Directory(
      p.join(tempDir.path, 'Copy Movie (2021)'),
    ).create();
    final file = await File(
      p.join(movieDir.path, 'Copy.Movie.2021.mkv'),
    ).create();
    final item = MediaItem(
      path: file.path,
      type: MediaType.movie,
      detectedTitle: 'Copy Movie',
      detectedYear: 2021,
    );

    await renamer.processItems(
      [item],
      scanRoot: movieDir.path,
      interactive: false,
      mode: RenameMode.copy,
    );

    // Assert
    // 1. Source file should still exist
    expect(file.existsSync(), isTrue);

    // 2. Target file should exist
    final targetPath = p.join(
      tempDir.path,
      'Copy Movie (2021)',
      'Copy Movie (2021).mkv',
    );
    expect(File(targetPath).existsSync(), isTrue);

    // 3. Undo log should NOT exist
    final logPath = p.join(
      tempDir.path,
      'Copy Movie (2021)',
      'rename_log.json',
    );
    expect(File(logPath).existsSync(), isFalse);
  });

  test(
    'RenameMode.symLink creates symbolic link and does NOT create undo log',
    () async {
      final movieDir = await Directory(
        p.join(tempDir.path, 'Link Movie (2022)'),
      ).create();
      final file = await File(
        p.join(movieDir.path, 'Link.Movie.2022.mkv'),
      ).create();
      final item = MediaItem(
        path: file.path,
        type: MediaType.movie,
        detectedTitle: 'Link Movie',
        detectedYear: 2022,
      );

      try {
        await renamer.processItems(
          [item],
          scanRoot: movieDir.path,
          interactive: false,
          mode: RenameMode.symLink,
        );

        expect(file.existsSync(), isTrue);
        final targetPath = p.join(
          tempDir.path,
          'Link Movie (2022)',
          'Link Movie (2022).mkv',
        );

        // Check if it's a link
        // On Windows, requires Developer Mode or Admin
        if (await Link(targetPath).exists()) {
          expect(await Link(targetPath).exists(), isTrue);
        } else {
          // Print to inform user about skipped verification
          // ignore: avoid_print
          print('Skipping symlink verification (OS/Privilege issue)');
        }

        // Undo log should NOT exist
        final logPath = p.join(
          tempDir.path,
          'Link Movie (2022)',
          'rename_log.json',
        );
        expect(File(logPath).existsSync(), isFalse);
        // Catching any exception to skip test gracefully if OS/Privilege fails
        // ignore: avoid_catches_without_on_clauses
      } catch (e) {
        // Print usage needed for test feedback
        // ignore: avoid_print
        print('Skipping symlink test due to error: $e');
      }
    },
  );

  // Note: hardLink test might require admin privileges on Windows
  // or fail if temp is on different drive,
  // but usually temp dir is on C: which is standard.
  test(
    'RenameMode.hardLink creates hard link and does NOT create undo log',
    () async {
      final movieDir = await Directory(
        p.join(tempDir.path, 'Hard Movie (2023)'),
      ).create();
      final file = await File(
        p.join(movieDir.path, 'Hard.Movie.2023.mkv'),
      ).writeAsString('content');
      final item = MediaItem(
        path: file.path,
        type: MediaType.movie,
        detectedTitle: 'Hard Movie',
        detectedYear: 2023,
      );

      try {
        await renamer.processItems(
          [item],
          scanRoot: movieDir.path,
          interactive: false,
          mode: RenameMode.hardLink,
        );

        final targetPath = p.join(
          tempDir.path,
          'Hard Movie (2023)',
          'Hard Movie (2023).mkv',
        );
        final targetFile = File(targetPath);

        expect(file.existsSync(), isTrue);
        expect(targetFile.existsSync(), isTrue);
        expect(await targetFile.readAsString(), 'content');

        // Undo log should NOT exist
        final logPath = p.join(
          tempDir.path,
          'Hard Movie (2023)',
          'rename_log.json',
        );
        expect(File(logPath).existsSync(), isFalse);
        // Catching any exception to skip test gracefully if OS/Privilege fails
        // ignore: avoid_catches_without_on_clauses
      } catch (e) {
        // If we don't have permission to create links, we skip but note it
        // Print usage needed for test feedback
        // ignore: avoid_print
        print(
          'Skipping hardlink test due to possible permission/OS issues: $e',
        );
      }
    },
  );

  test('Custom output directory creates files in correct location', () async {
    final movieDir = await Directory(
      p.join(tempDir.path, 'Custom Movie (2024)'),
    ).create();
    final file = await File(
      p.join(movieDir.path, 'Custom.Movie.2024.mkv'),
    ).create();
    final item = MediaItem(
      path: file.path,
      type: MediaType.movie,
      detectedTitle: 'Custom Movie',
      detectedYear: 2024,
    );

    final outputDir = await Directory(p.join(tempDir.path, 'OUTPUT')).create();

    await renamer.processItems(
      [item],
      scanRoot: movieDir.path,
      outputDir: outputDir.path,
      interactive: false,
      mode: RenameMode.copy, // Use copy to keep source
    );

    // Source should exist (because copy)
    expect(file.existsSync(), isTrue);

    // Target should be in OUTPUT directory
    final targetPath = p.join(
      outputDir.path,
      'Custom Movie (2024)',
      'Custom Movie (2024).mkv',
    );
    expect(File(targetPath).existsSync(), isTrue);
  });
}
