import 'dart:typed_data';

enum ScanStatus { running, completed, incomplete, cancelled, interrupted }

enum IssueKind {
  denied,
  missing,
  link,
  cloud,
  io,
  indexExcluded,
  userExcluded,
  unverifiedHardLink,
  journalGap;

  bool get meansMissingData => this == denied || this == missing || this == io;
}

enum ScanMetric { logical, allocated }

enum ScanSortColumn { name, size, ratio, modified }

typedef ScanSort = ({ScanSortColumn column, bool ascending});

const defaultScanSort = (column: ScanSortColumn.size, ascending: false);

enum ScanBackend { windows, find, dart }

class ScanAlias {
  const ScanAlias(this.path, this.attributed);

  final String path;
  final bool attributed;
}

class ScanIssue {
  const ScanIssue(this.path, this.kind, {this.code});

  final String path;
  final IssueKind kind;
  final int? code;
}

class ScanEntry {
  const ScanEntry({
    required this.id,
    required this.name,
    required this.path,
    required this.directory,
    required this.logicalBytes,
    required this.allocatedBytes,
    required this.metric,
    required this.modifiedMillis,
    required this.pending,
    required this.hasGaps,
    required this.issue,
    this.hardLink = false,
    this.attributed = false,
    this.fileIdentity,
  });

  final int id;
  final String name;
  final String path;
  final bool directory;
  final int logicalBytes;
  final int allocatedBytes;
  final ScanMetric metric;
  final int? modifiedMillis;
  final bool pending;
  final bool hasGaps;
  final IssueKind? issue;
  final bool hardLink;
  final bool attributed;
  final Uint8List? fileIdentity;

  int get bytes =>
      metric == ScanMetric.allocated ? allocatedBytes : logicalBytes;

  bool get canEnter => directory && issue == null;
}

const scanPageSize = 100;
const scanMapSize = 40;

class ScanView {
  const ScanView({
    required this.scanId,
    required this.requestId,
    required this.status,
    required this.breadcrumbs,
    required this.entries,
    required this.offset,
    required this.childCount,
    required this.examined,
    required this.elapsed,
    required this.directoryCount,
    required this.issueCounts,
    required this.issueSamples,
    required this.mapEntries,
    required this.allocationSupported,
    required this.measuredFiles,
    required this.eligibleFiles,
    this.sort = defaultScanSort,
    this.mapRanks = const {},
    this.indexBytes = 0,
    this.volumeUsedBytes,
    this.finishedAt,
    this.volumeIdentity,
    this.error,
    this.lowSpace = false,
    this.archiveFilename,
  });

  final int scanId;
  final int requestId;
  final ScanStatus status;
  final List<ScanEntry> breadcrumbs;
  final List<ScanEntry> entries;
  final int offset;
  final int childCount;
  final int examined;
  final Duration elapsed;
  final int directoryCount;
  final Map<IssueKind, int> issueCounts;
  final List<ScanIssue> issueSamples;
  final List<ScanEntry> mapEntries;
  final ScanSort sort;
  final Map<int, int> mapRanks;
  final bool allocationSupported;
  final int measuredFiles;
  final int eligibleFiles;
  final int indexBytes;
  final int? volumeUsedBytes;
  final DateTime? finishedAt;
  final String? volumeIdentity;
  final String? error;
  final bool lowSpace;
  final String? archiveFilename;

  bool get canUseAllocation =>
      allocationSupported && measuredFiles == eligibleFiles;
  ScanMetric get metric => breadcrumbs.first.metric;
  int get issueCount => issueCounts.values.fold(0, (sum, count) => sum + count);
}
