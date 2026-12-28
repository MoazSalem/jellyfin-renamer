import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:renamer/config/file_extensions.dart';
import 'package:renamer/metadata/models.dart';
import 'package:renamer/utils/logger.dart' as app_logger;
import 'package:renamer/utils/season_parser.dart';
import 'package:renamer/utils/title_processor.dart';

/// Scanner for discovering media files and their associated subtitle files.
class MediaScanner {
  /// Creates a new media scanner instance.
  ///
  /// [logger] logger instance, a default logger is used if not provided.
  MediaScanner({app_logger.AppLogger? logger})
    : _logger = logger ?? app_logger.AppLogger();

  final app_logger.AppLogger _logger;

  /// Scans the specified directory recursively for media files.
  ///
  /// Returns a list of [MediaItem] objects containing detected media files
  /// and their associated subtitle files.
  Future<ScanResult> scanDirectory(String rootPath) async {
    final videoFiles = <String>[];
    final subtitleFiles = <String>[];
    final rootDir = Directory(rootPath);

    if (!rootDir.existsSync()) {
      throw Exception('Directory does not exist: $rootPath');
    }

    // Collect all video and subtitle files
    await for (final entity in rootDir.list(recursive: true)) {
      if (entity is File) {
        final filePath = entity.path;
        if (_isVideoFile(filePath)) {
          videoFiles.add(filePath);
        } else if (_isSubtitleFile(filePath)) {
          subtitleFiles.add(filePath);
        }
      }
    }

    // Process video files and associate subtitles
    final items = <MediaItem>[];
    final associatedSubtitlePaths = <String>{};

    for (final videoPath in videoFiles) {
      final mediaItem = await _analyzeFile(videoPath, rootPath);
      if (mediaItem != null) {
        // Find associated subtitle files
        final associatedSubtitles = _findAssociatedSubtitles(
          videoPath,
          subtitleFiles,
        );
        associatedSubtitlePaths.addAll(associatedSubtitles);

        final mediaItemWithSubtitles = mediaItem.copyWith(
          subtitlePaths: associatedSubtitles,
        );
        items.add(mediaItemWithSubtitles);
      }
    }

    final unassociatedSubtitles = subtitleFiles
        .where((path) => !associatedSubtitlePaths.contains(path))
        .toList();

    return ScanResult(
      items: items,
      unassociatedSubtitles: unassociatedSubtitles,
    );
  }

  bool _isVideoFile(String filePath) {
    final extension = path.extension(filePath).toLowerCase();
    return FileExtensions.video.contains(extension);
  }

  bool _isSubtitleFile(String filePath) {
    final extension = path.extension(filePath).toLowerCase();
    return FileExtensions.subtitle.contains(extension);
  }

  List<String> _findAssociatedSubtitles(
    String videoPath,
    List<String> subtitleFiles,
  ) {
    final videoDir = path.dirname(videoPath);
    final videoName = path.basenameWithoutExtension(videoPath);
    final associatedSubtitles = <String>[];

    for (final subtitlePath in subtitleFiles) {
      final subtitleDir = path.dirname(subtitlePath);
      final subtitleName = path.basenameWithoutExtension(subtitlePath);

      // Only consider subtitles in the same directory
      if (subtitleDir != videoDir) continue;

      // Check various matching patterns
      if (_isSubtitleForVideo(videoName, subtitleName)) {
        associatedSubtitles.add(subtitlePath);
      }
    }

    return associatedSubtitles;
  }

  bool _isSubtitleForVideo(String videoName, String subtitleName) {
    // Normalize both names for comparison
    final normalizedVideo = _normalizeForSubtitleMatching(videoName);
    final normalizedSubtitle = _normalizeForSubtitleMatching(subtitleName);

    // Exact match after normalization
    if (normalizedVideo == normalizedSubtitle) return true;

    // Episode code matching - check if both have the same episode code
    final videoEpisodeMatch = RegExp(
      r'S(\d{1,2})[\s._-]*E(\d{1,2})',
      caseSensitive: false,
    ).firstMatch(videoName);
    final subtitleEpisodeMatch = RegExp(
      r'S(\d{1,2})[\s._-]*E(\d{1,2})',
      caseSensitive: false,
    ).firstMatch(subtitleName);

    if (videoEpisodeMatch != null && subtitleEpisodeMatch != null) {
      final videoEpisode =
          'S${videoEpisodeMatch.group(1)}E${videoEpisodeMatch.group(2)}';
      final subtitleEpisode =
          'S${subtitleEpisodeMatch.group(1)}E${subtitleEpisodeMatch.group(2)}';
      if (videoEpisode == subtitleEpisode) return true;
      // If both have SxxExx but they are DIFFERENT, return false immediately.
      // This prevents falling through to "Common words matching" which might
      // match them based on the show name.
      return false;
    }

    // Check if they have the same episode code
    // even if one doesn't have it extracted
    if (videoEpisodeMatch != null || subtitleEpisodeMatch != null) {
      final episodeCode = videoEpisodeMatch != null
          ? 'S${videoEpisodeMatch.group(1)}E${videoEpisodeMatch.group(2)}'
          : 'S${subtitleEpisodeMatch!.group(1)}'
                'E${subtitleEpisodeMatch.group(2)}';
      if (videoName.contains(episodeCode) &&
          subtitleName.contains(episodeCode)) {
        return true;
      }
    }

    // Common words matching - check if they share significant words
    final videoWords = _extractSignificantWords(normalizedVideo);
    final subtitleWords = _extractSignificantWords(normalizedSubtitle);

    // If they share at least 2 significant words, consider them related
    final commonWords = videoWords.intersection(subtitleWords);
    if (commonWords.length >= 2) return true;

    // If we are dealing with simple numbered files, they must match exactly.
    final isVideoNumeric = RegExp(r'^\d+$').hasMatch(normalizedVideo);
    final isSubtitleNumeric = RegExp(r'^\d+$').hasMatch(normalizedSubtitle);
    if (isVideoNumeric && isSubtitleNumeric) {
      return false; // Exact match was already checked,
      // so these are different numbers.
    }

    // One name contains a significant portion of the other
    if (normalizedSubtitle.contains(normalizedVideo)) {
      // This is generally safe, e.g., subtitle has extra language tags
      return true;
    }

    if (normalizedVideo.contains(normalizedSubtitle)) {
      // This is less safe. Disallow if the subtitle is purely numeric,
      // as it's too ambiguous and leads to false positives
      // (e.g., '2' in 'S01E02').
      if (isSubtitleNumeric) {
        return false;
      }
      return true;
    }

    return false;
  }

  String _normalizeForSubtitleMatching(String name) {
    // Remove common quality indicators and extra info
    var normalized = name;
    for (final indicator in filenameFilterWords) {
      normalized = normalized.replaceAll(
        RegExp(r'\b' + RegExp.escape(indicator) + r'\b', caseSensitive: false),
        '',
      );
    }
    return normalized
        .replaceAll(RegExp(r'\([^)]*\)'), '') // Remove parentheses content
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  Set<String> _extractSignificantWords(String text) {
    // Extract words that are likely to be meaningful for matching
    final words = text.split(RegExp(r'\s+'));
    return words.where((word) {
      // Keep words that are not just numbers,
      // single chars, or common quality terms
      return word.length > 2 &&
          !RegExp(r'^\d+$').hasMatch(word) &&
          !filenameFilterWords.contains(word.toLowerCase());
    }).toSet();
  }

  Future<MediaItem?> _analyzeFile(String filePath, String rootPath) async {
    try {
      final fileName = path.basenameWithoutExtension(filePath);

      // Detect media type based on filename and path
      final mediaType = _detectTypeFromFilename(filePath);

      // Extract basic title and year from filename
      final titleInfo = _extractTitleInfo(fileName);

      // Extract episode info if it's a TV show
      Episode? episode;
      if (mediaType == MediaType.tvShow) {
        episode = extractEpisodeInfo(filePath);
      }

      return MediaItem(
        path: filePath,
        type: mediaType,
        detectedTitle: titleInfo.title,
        detectedYear: titleInfo.year,
        episode: episode,
      );
    } on Exception catch (_) {
      // Skip files that can't be analyzed
      return null;
    }
  }

  /// Extracts episode information from the given file path.
  Episode? extractEpisodeInfo(String filePath) {
    _logger.debug('_extractEpisodeInfo called for filePath: $filePath');
    final fileName = path.basenameWithoutExtension(filePath);
    final parentDirName = path.basename(path.dirname(filePath));
    _logger.debug('fileName: $fileName, parentDirName: $parentDirName');

    // SxxExx Patterns (most specific first)
    // Pattern 1: S01E01-E02 or S01E01E02 or S01.E01 (multi-episode)
    // Allows optional space/dot/dash/underscore between Sxx and Exx, and between episodes
    final multiEpMatch = RegExp(
      r'S(\d{1,2})[\s._-]*E(\d{1,2})[\s._-]*E(\d{1,2})',
      caseSensitive: false,
    ).firstMatch(fileName);
    if (multiEpMatch != null) {
      _logger.debug('Matched multi-episode SxxExx-Exx pattern.');
      final seasonNum = int.parse(multiEpMatch.group(1)!);
      final startEp = int.parse(multiEpMatch.group(2)!);
      final endEp = int.parse(multiEpMatch.group(3)!);
      return Episode(
        seasonNumber: seasonNum,
        episodeNumberStart: startEp,
        episodeNumberEnd: endEp,
        title: _extractEpisodeTitle(fileName, multiEpMatch.end),
      );
    }

    // Pattern 1a: S01E01-02 (multi-episode without E prefix)
    // Allows optional space/dot/dash/underscore between Sxx and Exx
    final multiEpDashMatch = RegExp(
      r'S(\d{1,2})[\s._-]*E(\d{1,2})[\s._-]*-\s*(\d{1,2})(?![\d])',
      caseSensitive: false,
    ).firstMatch(fileName);
    if (multiEpDashMatch != null) {
      _logger.debug('Matched multi-episode SxxExx-xx pattern.');
      final seasonNum = int.parse(multiEpDashMatch.group(1)!);
      final startEp = int.parse(multiEpDashMatch.group(2)!);
      final endEp = int.parse(multiEpDashMatch.group(3)!);
      return Episode(
        seasonNumber: seasonNum,
        episodeNumberStart: startEp,
        episodeNumberEnd: endEp,
        title: _extractEpisodeTitle(fileName, multiEpDashMatch.end),
      );
    }

    // Pattern 2: S01E01 (single) - allows optional space, dot, dash, underscore
    final singleEpMatch = RegExp(
      r'S(\d{1,2})[\s._-]*E(\d{1,2}(?:\.\d{1,2})?)(?!\d)',
      caseSensitive: false,
    ).firstMatch(fileName);
    if (singleEpMatch != null) {
      _logger.debug('Matched single SxxExx pattern.');
      final seasonNum = int.parse(singleEpMatch.group(1)!);
      final episodeNum = num.parse(singleEpMatch.group(2)!);
      return Episode(
        seasonNumber: seasonNum,
        episodeNumberStart: episodeNum,
        title: _extractEpisodeTitle(fileName, singleEpMatch.end),
      );
    }

    // Pattern 2b: NxYY format (e.g., 1x01, 02x15)
    final nxYYMatch = RegExp(
      r'(\d{1,2})x(\d{1,2}(?:\.\d{1,2})?)(?!\d)',
      caseSensitive: false,
    ).firstMatch(fileName);
    if (nxYYMatch != null) {
      _logger.debug('Matched NxYY format pattern.');
      final seasonNum = int.parse(nxYYMatch.group(1)!);
      final episodeNum = num.parse(nxYYMatch.group(2)!);
      return Episode(
        seasonNumber: seasonNum,
        episodeNumberStart: episodeNum,
        title: _extractEpisodeTitle(fileName, nxYYMatch.end),
      );
    }

    // Pattern 4: EP/E pattern (check before 3-digit to avoid false matches)
    // Matches: EP 05, E05, e3, Ep-01, الحلقة 1, etc.
    final ePatternMatch = RegExp(
      r'(?:\bep?[\s-]*|الحلقة\s*)(\d+(?:\.\d{1,2})?)(?!\d)',
      caseSensitive: false,
    ).firstMatch(fileName);
    if (ePatternMatch != null) {
      _logger.debug('Matched EP/E pattern.');
      final episodeNum = num.parse(ePatternMatch.group(1)!);

      // Try to get season from parent folder
      final seasonNum = extractSeasonFromDirName(parentDirName) ?? 1;
      return Episode(
        seasonNumber: seasonNum,
        episodeNumberStart: episodeNum,
        title: _extractEpisodeTitle(fileName, ePatternMatch.end),
      );
    }

    // Pattern: Anime Release Group [Group] Title - 01 [Tags]
    // Check this FIRST as it is very specific and high confidence.
    // This avoids issues where other patterns (like 3-digit) match parts of the
    // tags (e.g. x.264 -> 264).
    final animeGroupMatch = RegExp(
      r'^\[.+?\][-\s_]*.+?[-\s_]+(\d{1,4}(?:\.\d{1,2})?)(?!\d)',
    ).firstMatch(fileName);
    if (animeGroupMatch != null) {
      _logger.debug('Matched Anime Release Group pattern.');
      // Extract the episode number from the pattern
      final episodeNum = num.parse(animeGroupMatch.group(1)!);
      final seasonNum = extractSeasonFromDirName(parentDirName) ?? 1;
      return Episode(seasonNumber: seasonNum, episodeNumberStart: episodeNum);
    }

    final cleanTitle =
        TitleProcessor.extractTitleUntilKeywords(fileName).title ?? '';
    final isPureNumberTitle = RegExp(r"^[\d\s\-_.,']+$").hasMatch(cleanTitle);

    // 3-Digit Patterns
    // Pattern 3: 323-324 or 323-24
    final threeDigitMultiMatch = RegExp(
      r'\b(\d{1,2})(\d{2})[-_](?:\d{1,2})?(\d{2})\b',
    ).firstMatch(fileName);
    if (threeDigitMultiMatch != null) {
      _logger.debug('Matched 3-digit multi-episode pattern.');
      final seasonNum = int.parse(threeDigitMultiMatch.group(1)!);
      final startEp = int.parse(threeDigitMultiMatch.group(2)!);
      final endEp = int.parse(threeDigitMultiMatch.group(3)!);
      if (seasonNum > 0 && startEp > 0 && endEp > 0) {
        // Validate against season folder if present
        final folderSeason = extractSeasonFromDirName(parentDirName);
        if (folderSeason != null && folderSeason != seasonNum) {
          _logger.debug(
            'Skipping 3-digit pattern because folder season ($folderSeason) '
            'mismatches parsed season ($seasonNum).',
          );
        } else if (folderSeason == null && isPureNumberTitle) {
          _logger.debug(
            'Skipping 3-digit multi pattern for pure numbers without season folder.',
          );
        } else {
          return Episode(
            seasonNumber: seasonNum,
            episodeNumberStart: startEp,
            episodeNumberEnd: endEp,
          );
        }
      }
    }

    // Pattern 5: 101 (single) - 3-digit episode code
    final threeDigitMatch = RegExp(
      r'(?<!\d[-_])\b(\d{1,2})(\d{2})\b(?![-_]\d)',
    ).firstMatch(fileName);
    if (threeDigitMatch != null) {
      _logger.debug('Matched 3-digit single episode pattern.');
      final seasonNum = int.parse(threeDigitMatch.group(1)!);
      final episodeNum = int.parse(threeDigitMatch.group(2)!);

      // Allow season 0 (e.g. 001 -> S00E01 or just E01?)
      // Usually 001 is absolute numbering E01.
      // If seasonNum is 0, we can default to Season 1 for absolute numbering
      // convenience? Or keep it as Season 0 (Specials).
      // Let's assume Season 1 if seasonNum is 0, unless it's explicitly S00.
      // But here we parsed '0' from '001'.
      final effectiveSeason = seasonNum == 0 ? 1 : seasonNum;

      if (seasonNum >= 0 && seasonNum < 50 && episodeNum > 0) {
        // Validate against season folder if present
        final folderSeason = extractSeasonFromDirName(parentDirName);
        // Note: if seasonNum is 0 (from 001), effectiveSeason is 1.
        // If folder is Season 1, folderSeason is 1.
        // If 001 in Season 1: seasonNum=0, folderSeason=1. Mismatch?
        // Yes, 0 != 1. So we skip.
        // Then it falls through to Season Context.
        // Season Context sees "Season 1", matches "001" as 1. Result: S1 E1.
        // Same result.

        // If 101 in Season 1: seasonNum=1, folderSeason=1. Match.
        // Result: S1 E1.

        // If 101 in Season 2: seasonNum=1, folderSeason=2. Mismatch. Skip.
        // Fall through to Season Context.
        // Season Context sees "Season 2", matches "101" as 101. Result: S2 E101

        if (folderSeason != null && folderSeason != seasonNum) {
          _logger.debug(
            'Skipping 3-digit pattern because folder season ($folderSeason)'
            ' mismatches parsed season ($seasonNum).',
          );
        } else if (folderSeason == null && isPureNumberTitle) {
          _logger.debug(
            'Skipping 3-digit pattern for pure number without season folder.',
          );
        } else {
          return Episode(
            seasonNumber: effectiveSeason,
            episodeNumberStart: episodeNum,
          );
        }
      }
    }

    // Pattern: Bracketed or Parenthesized number [01] or (01)
    final bracketedMatch = RegExp(
      r'[\[\(](\d{1,3}(?:\.\d{1,2})?)[\]\)]',
    ).firstMatch(fileName);
    if (bracketedMatch != null) {
      _logger.debug('Matched bracketed/parenthesized number pattern.');
      final parsedNum = num.parse(bracketedMatch.group(1)!);
      // Avoid matching years (e.g. [2023] or (2023))
      if (parsedNum < 1900) {
        final seasonNum = extractSeasonFromDirName(parentDirName) ?? 1;
        return Episode(seasonNumber: seasonNum, episodeNumberStart: parsedNum);
      }
    }

    // Season Folder Context Patterns
    final seasonNum = extractSeasonFromDirName(parentDirName);
    if (seasonNum != null) {
      _logger.debug(
        'Matched season in parent directory: $parentDirName',
      );

      // Pattern 6a: 12-13
      final folderMultiMatch = RegExp(
        r'^(\d{1,2})[-_](\d{1,2})$',
      ).firstMatch(fileName);
      if (folderMultiMatch != null) {
        _logger.debug('Matched multi-episode pattern in season folder.');
        final startEp = int.parse(folderMultiMatch.group(1)!);
        final endEp = int.parse(folderMultiMatch.group(2)!);
        return Episode(
          seasonNumber: seasonNum,
          episodeNumberStart: startEp,
          episodeNumberEnd: endEp,
        );
      }

      // Pattern 6b: 12 (single)
      final episodeFileMatch = RegExp(
        r'^(\d{1,3}(?:\.\d{1,2})?)$',
      ).firstMatch(fileName);
      if (episodeFileMatch != null) {
        _logger.debug('Matched single episode pattern in season folder.');
        final episodeNum = num.parse(episodeFileMatch.group(1)!);
        return Episode(seasonNumber: seasonNum, episodeNumberStart: episodeNum);
      }

      // Pattern 6c: Attached number (e.g. ShingekinoKyojin1)
      // Only if we are in a season folder, we can be more aggressive.
      // We look for a number at the very end of the string.
      final attachedNumberMatch = RegExp(
        r'(\d{1,3}(?:\.\d{1,2})?)$',
      ).firstMatch(fileName);
      if (attachedNumberMatch != null) {
        _logger.debug('Matched attached number pattern in season folder.');
        final episodeNum = num.parse(attachedNumberMatch.group(1)!);
        return Episode(seasonNumber: seasonNum, episodeNumberStart: episodeNum);
      }

      _logger.debug('No episode number match in filename for season folder.');
    }
    _logger.debug('No season match in parent directory.');

    // Pattern 7: Fallback for "episode XX" format
    final episodeWordMatch = RegExp(
      r'episode\s*(\d+(?:\.\d{1,2})?)(?!\d)',
      caseSensitive: false,
    ).firstMatch(fileName);
    if (episodeWordMatch != null) {
      final episodeNum = num.parse(episodeWordMatch.group(1)!);
      final seasonNum = extractSeasonFromDirName(parentDirName) ?? 1;
      return Episode(
        seasonNumber: seasonNum,
        episodeNumberStart: episodeNum,
        title: _extractEpisodeTitle(fileName, episodeWordMatch.end),
      );
    }

    // Pattern 8: Concatenated Show Name + Number (e.g. YakusokunoNeverland10)
    // Refined to handle fuzzy matches(e.g.NarutoShippuuden vs Naruto shippuden)
    // 1. Try to split filename into Text + Number
    final concatMatch = RegExp(
      r'^([a-zA-Z0-9]+?)(\d{1,4}(?:\.\d{1,2})?)(?:[-_]+(\d{1,4}(?:\.\d{1,2})?))?(?!\d)(?:END)?$',
    ).firstMatch(fileName);
    if (concatMatch != null) {
      final textPart = concatMatch.group(1)!;
      final numberPart = concatMatch.group(2)!;
      final endNumberPart = concatMatch.group(3);

      // Verify text part matches parent directory
      if (_isFuzzyMatch(textPart, parentDirName)) {
        _logger.debug('Matched concatenated show name pattern (fuzzy).');
        final episodeNum = num.parse(numberPart);
        final endEpisodeNum = endNumberPart != null
            ? num.parse(endNumberPart)
            : null;
        final seasonNum = extractSeasonFromDirName(parentDirName) ?? 1;
        return Episode(
          seasonNumber: seasonNum,
          episodeNumberStart: episodeNum,
          episodeNumberEnd: endEpisodeNum,
        );
      }
    }

    // Pattern 9: Title-Episode pattern (e.g., "Show Name - 01 [Extra]")
    final titleEpisodeMatch = RegExp(
      r'^(.+?)[-\s_]+(\d{1,4}(?:\.\d{1,2})?)(?:[-_]+(\d{1,4}(?:\.\d{1,2})?))?(?!\d)(?:[-\s_\[\(].*)?$',
    ).firstMatch(fileName);
    if (titleEpisodeMatch != null) {
      final titlePart = titleEpisodeMatch.group(1)!.trim();
      final episodeNum = num.parse(titleEpisodeMatch.group(2)!);
      final endEpisodeNumStr = titleEpisodeMatch.group(3);
      final endEpisodeNum = endEpisodeNumStr != null
          ? num.parse(endEpisodeNumStr)
          : null;

      // Verify against parent directory to be safe
      if (_isFuzzyMatch(titlePart, parentDirName)) {
        final seasonNum = extractSeasonFromDirName(parentDirName) ?? 1;
        return Episode(
          seasonNumber: seasonNum,
          episodeNumberStart: episodeNum,
          episodeNumberEnd: endEpisodeNum,
        );
      }
    }

    // 10. Absolute Numbering Fallback
    if (isPureNumberTitle) {
      // 10a. Multi-episode absolute numbering (e.g. 100-101.mp4, 268.269)
      final absoluteMultiMatch = RegExp(
        r'^[\s\-_.,'
        "'"
        r']*(\d{1,4})[\s\-_.,'
        "'"
        r']+(\d{1,4})[\s\-_.,'
        "'"
        r']*$',
      ).firstMatch(cleanTitle);
      if (absoluteMultiMatch != null) {
        _logger.debug('Matched absolute multi-episode numbering fallback.');
        final startEp = int.parse(absoluteMultiMatch.group(1)!);
        final endEp = int.parse(absoluteMultiMatch.group(2)!);
        final seasonNum = extractSeasonFromDirName(parentDirName) ?? 1;
        return Episode(
          seasonNumber: seasonNum,
          episodeNumberStart: startEp,
          episodeNumberEnd: endEp,
        );
      }

      // 10b. Single episode absolute numbering (e.g. 100.mp4, 1000.mp4, 402 Bluray)
      final absoluteMatch = RegExp(
        r'^[\s\-_.,'
        "'"
        r']*(\d{1,4}(?:\.\d{1,2})?)[\s\-_.,'
        "'"
        r']*$',
      ).firstMatch(cleanTitle);
      if (absoluteMatch != null) {
        _logger.debug('Matched absolute numbering fallback.');
        final episodeNum = num.parse(absoluteMatch.group(1)!);
        final seasonNum = extractSeasonFromDirName(parentDirName) ?? 1;
        return Episode(seasonNumber: seasonNum, episodeNumberStart: episodeNum);
      }
    }

    // 11. Parenthesized Number (e.g. Show Name (1))
    final parenMatch = RegExp(
      r'^(.+?)\s*\((\d{1,4}(?:\.\d+)?)\)(?:[^\/]*)$',
    ).firstMatch(fileName);
    if (parenMatch != null) {
      final numberStr = parenMatch.group(2)!;
      final number = num.parse(numberStr);
      // Simple heuristic: if > 1900 and < 2100, likely a year, ignore.
      if (number < 1900 || number > 2100) {
        return Episode(
          seasonNumber: 1,
          episodeNumberStart: number,
        );
      }
    }

    return null;
  }

  String? _extractEpisodeTitle(String fileName, int episodeCodeEnd) {
    final String suffix = fileName.substring(episodeCodeEnd);
    if (!RegExp(r'^[\s._\[(\-]').hasMatch(suffix)) return null;

    // Technical tags can follow the title or make up the entire suffix.
    final RegExpMatch? releaseTag = RegExp(
      r'(?:^|[\s._\[(\-])(?:\d{3,4}p|4k|web[ ._-]?(?:dl|rip)|'
      'blu[ ._-]?ray|bdrip|brrip|dvdrip|hdtv|[xh]26[45]|hevc|avc|'
      r'aac|ddp?\d(?:\.\d)?|ac3|dts|flac|8bit|10bit)'
      r'(?=$|[\s._\])\-])',
      caseSensitive: false,
    ).firstMatch(suffix);
    String title = suffix.substring(0, releaseTag?.start ?? suffix.length);
    if (releaseTag != null) {
      title = title.replaceFirst(RegExp(r'[\s._\[(\-]+$'), '');
    }
    title = title.replaceFirst(RegExp(r'^[\s._-]+'), '').trim();
    if (suffix.startsWith('.') || suffix.startsWith('_')) {
      title = title.replaceAll(RegExp('[._]+'), ' ').trim();
    }
    return title.isEmpty ? null : title;
  }

  MediaType _detectTypeFromFilename(String filePath) {
    final fileName = path.basenameWithoutExtension(filePath);
    final parentDirName = path.basename(path.dirname(filePath));

    // 1. SxxExx patterns (unambiguous TV - check before year because show
    // title might contain year e.g. Show.2020.S01.E01)
    if (RegExp(
      r'S\d{1,2}[\s._-]*E\d{1,2}',
      caseSensitive: false,
    ).hasMatch(fileName)) {
      return MediaType.tvShow;
    }

    // NxYY patterns (e.g., 1x01, 02x15)
    if (RegExp(
      r'\d{1,2}x\d{1,2}',
      caseSensitive: false,
    ).hasMatch(fileName)) {
      return MediaType.tvShow;
    }

    // 2. Movie year pattern
    // Year in filename (e.g., "Movie.2010.mkv", "(2013)")
    if (RegExp(
      r'(?:^|[\W_])((?:19|20)\d{2})(?:$|[\W_])',
    ).hasMatch(fileName)) {
      return MediaType.movie;
    }

    // 2a. Movie year in parent folder (e.g., "State Of Play (2009)")
    if (RegExp(
      r'(?:^|[\W_])((?:19|20)\d{2})(?:$|[\W_])',
    ).hasMatch(parentDirName)) {
      return MediaType.movie;
    }

    if (RegExp(
      r'episode\s*\d+',
      caseSensitive: false,
    ).hasMatch(fileName)) {
      return MediaType.tvShow;
    }

    if (RegExp(
      r'(?:\bep?[\s-]*|الحلقة\s*)'
      r'(\d+(?:\.\d{1,2})?)(?!\d)',
      caseSensitive: false,
    ).hasMatch(fileName)) {
      return MediaType.tvShow;
    }

    // Pattern: Bracketed number [01]
    final bracketedMatch = RegExp(
      r'\[(\d{1,3})\]',
    ).firstMatch(fileName);
    if (bracketedMatch != null) {
      final num = int.parse(bracketedMatch.group(1)!);
      if (num < 1900) {
        return MediaType.tvShow;
      }
    }

    // Pattern: Parenthesized number (1) or (01)
    // Ignore years (1900-2100) and small numbers at end of filename
    // (common download site pattern like "(1)" for copy number)
    final parenMatch = RegExp(
      r'\((\d{1,4}(?:\.\d+)?)\)',
    ).allMatches(fileName);
    for (final match in parenMatch) {
      final numStr = match.group(1)!;
      if (!numStr.contains('.')) {
        final num = int.parse(numStr);
        if (num < 1900 || num > 2100) {
          // Only treat as episode if preceded by "episode" or "ep"
          // keyword, or if it's a known season/episode pattern
          final beforeMatch = fileName.substring(
            0,
            match.start,
          );
          if (RegExp(
            r'(?:season|ep(?:isode)?)\s*$',
            caseSensitive: false,
          ).hasMatch(beforeMatch)) {
            return MediaType.tvShow;
          }
        }
      } else {
        return MediaType.tvShow;
      }
    }

    // Pattern: Real anime release group
    // [Group] Title - 01 [Tags]
    // Must have dash/underscore before episode number
    if (RegExp(
      r'^\[.+?\]\s*[-_]\s*.+?\s*[-_]\s*\d{1,4}'
      r'(?:\.\d{1,2})?(?!\d)',
    ).hasMatch(fileName)) {
      return MediaType.tvShow;
    }

    // 3. Season folder context (unambiguous TV)
    if (extractSeasonFromDirName(parentDirName) != null) {
      // Check for numbered files inside
      if (RegExp(
        r'^\d{1,3}(?:\.\d{1,2})?'
        r'([-_]\d{1,3}(?:\.\d{1,2})?)?$',
      ).hasMatch(fileName)) {
        return MediaType.tvShow;
      }
      // Check for attached number at end (e.g. ShowName1)
      if (RegExp(
        r'\d{1,3}(?:\.\d{1,2})?$',
      ).hasMatch(fileName)) {
        return MediaType.tvShow;
      }
      // Check for parenthesized or bracketed number
      if (RegExp(
        r'[\[\(]\d{1,3}(?:\.\d{1,2})?[\]\)]',
      ).hasMatch(fileName)) {
        return MediaType.tvShow;
      }
    }

    // 3b. Movie keyword
    if (RegExp(
      r'\bmovie\b',
      caseSensitive: false,
    ).hasMatch(fileName)) {
      return MediaType.movie;
    }
    // Arabic Movie keyword
    if (fileName.contains('فلم')) {
      return MediaType.movie;
    }

    // 4. 3-digit episode patterns (now less ambiguous)
    if (RegExp(r'\b\d{3,4}\b').hasMatch(fileName)) {
      final match = RegExp(
        r'\b(\d{1,2})(\d{2})\b',
      ).firstMatch(fileName);
      if (match != null) {
        final seasonNum = int.parse(match.group(1)!);
        if (seasonNum >= 0 && seasonNum < 50) {
          return MediaType.tvShow;
        }
      }
    }

    // 5. Title-Episode pattern (e.g., "Show Name - 01 [Extra]")
    final titleEpisodeMatch = RegExp(
      r'^(.+?)[-\s_]+(\d{1,3}(?:\.\d{1,2})?)'
      r'(?!\d)(?:[-\s_\[\(].*)?$',
    ).firstMatch(fileName);
    if (titleEpisodeMatch != null) {
      final titlePart = titleEpisodeMatch.group(1)!.trim();
      final numberPart = titleEpisodeMatch.group(2)!;

      // Avoid matching years (e.g. "Movie 2023")
      if (numberPart.length == 4 &&
          (numberPart.startsWith('19') || numberPart.startsWith('20'))) {
        return MediaType.movie;
      }

      // Check for fuzzy match between title part and parent dir
      if (_isFuzzyMatch(titlePart, parentDirName)) {
        return MediaType.tvShow;
      }
    }

    // 6. Concatenated Show Name + Number
    final concatMatch = RegExp(
      r'^([a-zA-Z0-9]+?)(\d{1,4}(?:\.\d{1,2})?)'
      r'(?!\d)(?:END)?$',
    ).firstMatch(fileName);
    if (concatMatch != null) {
      final textPart = concatMatch.group(1)!;
      if (_isFuzzyMatch(textPart, parentDirName)) {
        return MediaType.tvShow;
      }
    }

    // 7. Absolute Numbering Fallback
    final cleanTitle =
        TitleProcessor.extractTitleUntilKeywords(fileName).title ?? '';
    final isPureNumberTitle = RegExp(
      r"^[\d\s\-_.,']+$",
    ).hasMatch(cleanTitle);

    if (isPureNumberTitle) {
      return MediaType.tvShow;
    }

    // 8. Default to movie if no TV patterns detected
    return MediaType.movie;
  }

  ({String? title, int? year}) _extractTitleInfo(String fileName) {
    // Use the comprehensive smart extraction method
    return TitleProcessor.extractTitleUntilKeywords(fileName);
  }

  bool _isFuzzyMatch(String title1, String title2) {
    final n1 = _normalizeForFuzzyMatching(title1);
    final n2 = _normalizeForFuzzyMatching(title2);

    // 1. Direct containment (after normalization)
    if (n1.contains(n2) || n2.contains(n1)) return true;

    // 1b. Containment without spaces (handles Zom100 vs Zom 100)
    final n1NoSpace = n1.replaceAll(' ', '');
    final n2NoSpace = n2.replaceAll(' ', '');
    if (n1NoSpace.contains(n2NoSpace) || n2NoSpace.contains(n1NoSpace)) {
      return true;
    }

    // 2. Acronym matching (e.g. V-FE'sS -> Vivy Fluorite Eye's Song)
    // Create acronyms from the *original* strings(but cleaned of special chars)
    final a1 = _createAcronym(title1);
    final a2 = _createAcronym(title2);

    // If one is an acronym of the other
    if (a1.length > 2 && n2.replaceAll(RegExp('[^a-z]'), '').contains(a1)) {
      return true;
    }
    if (a2.length > 2 && n1.replaceAll(RegExp('[^a-z]'), '').contains(a2)) {
      return true;
    }

    // 3. Token overlap
    // If they share significant tokens
    final tokens1 = _tokenize(n1);
    final tokens2 = _tokenize(n2);
    final intersection = tokens1.intersection(tokens2);

    // If they share at least 50% of tokens of the shorter string
    final minTokens = tokens1.length < tokens2.length
        ? tokens1.length
        : tokens2.length;
    if (minTokens > 0 && intersection.length >= (minTokens / 2).ceil()) {
      return true;
    }

    // 4. Consonant Match (handles romanization differences like Shippuuden vs
    // Shippuden)
    // Remove vowels and duplicate consonants
    final c1 = _toConsonants(n1);
    final c2 = _toConsonants(n2);
    if (c1.length > 3 && c2.length > 3) {
      // Only for reasonably long strings
      if (c1.contains(c2) || c2.contains(c1)) return true;
    }

    return false;
  }

  String _normalizeForFuzzyMatching(String text) {
    return text
        .toLowerCase()
        .replaceAll(RegExp(r'[._\-]'), ' ') // Replace separators with space
        .replaceAll(RegExp(r'[^a-z0-9\s]'), '') // Remove special chars
        .replaceAll(RegExp(r'\s+'), ' ') // Normalize spaces
        .trim();
  }

  String _createAcronym(String text) {
    final words = text
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), '')
        .split(RegExp(r'\s+'));
    return words.where((w) => w.isNotEmpty).map((w) => w[0]).join();
  }

  Set<String> _tokenize(String normalizedText) {
    return normalizedText.split(' ').where((t) => t.length > 1).toSet();
  }

  String _toConsonants(String text) {
    // Remove vowels and non-alphanumeric
    return text
        .toLowerCase()
        .replaceAll(RegExp('[^a-z0-9]'), '')
        .replaceAll(RegExp('[aeiou]'), '');
  }
}
