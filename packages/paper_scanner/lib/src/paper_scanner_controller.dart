
import 'package:flutter/foundation.dart';
import 'package:paper_scanner_platform_interface/paper_scanner_platform_interface.dart';

import 'logging.dart';
import 'paper_scan_result.dart';
import 'paper_scanner_options.dart';
import 'pdf_builder.dart';

/// The stages a scan session moves through.
enum ScanStage {
  initializing,
  permissionDenied,
  camera,
  crop,
  processing,
  finished,
}

/// Drives the entire scan flow.
class PaperScannerController extends ChangeNotifier {
  PaperScannerController({
    required this.options,
    PaperScannerPlatform? platform,
    PdfAssembler pdfAssembler = buildPdf,
  }) : _platform = platform ?? PaperScannerPlatform.instance,
       _pdfAssembler = pdfAssembler {
    _sessionFilter = options.initialFilter;
    _autoCapture = options.autoCapture;
  }

  final PaperScannerOptions options;
  final PaperScannerPlatform _platform;
  final PdfAssembler _pdfAssembler;

  ScanStage _stage = ScanStage.initializing;
  ScanStage get stage => _stage;

  final List<ScannedPage> _pages = <ScannedPage>[];

  List<ScannedPage> get pages =>
      List<ScannedPage>.unmodifiable(_pages);

  ScannedPage? _draft;
  ScannedPage? get draft => _draft;

  DetectedQuad? _liveQuad;
  DetectedQuad? get liveQuad => _liveQuad;

  bool _busy = false;
  bool get busy => _busy;

  String? _error;
  String? get error => _error;

  bool _liveDetectInFlight = false;
  bool _disposed = false;

  bool get canAddMore =>
      options.maxPages <= 0 || _pages.length < options.maxPages;

  bool get canFinish =>
      _pages.isNotEmpty && _pages.length >= options.minPages;

  int get pageCount => _pages.length;

  ScanFilter _sessionFilter = ScanFilter.original;
  ScanFilter get sessionFilter => _sessionFilter;

  void setSessionFilter(ScanFilter filter) {
    if (_sessionFilter == filter) return;
    _sessionFilter = filter;
    notifyListeners();
  }

  bool _autoCapture = true;
  bool get autoCapture => _autoCapture;

  void toggleAutoCapture() {
    _autoCapture = !_autoCapture;
    notifyListeners();
  }

  void markCameraReady() => _setStage(ScanStage.camera);

  void markPermissionDenied() =>
      _setStage(ScanStage.permissionDenied);

  void retryCamera() => _setStage(ScanStage.initializing);

  Future<void> detectLive(FrameData frame) async {
    if (_disposed ||
        !options.enableLiveDetection ||
        _liveDetectInFlight) {
      return;
    }

    _liveDetectInFlight = true;
    try {
      final result = await _platform.detectInFrame(frame);
      if (_disposed) return;
      _liveQuad = result;
      notifyListeners();
    } catch (e) {
      scannerLog('detectLive failed: $e');
    } finally {
      _liveDetectInFlight = false;
    }
  }

  // --- capture / crop / keep ---------------------------------------------

  /// Detects, crops and enhances the captured image before showing preview.
  Future<void> onCaptured(String path) async {
    _liveQuad = null;
    _error = null;

    final draft = ScannedPage(
      originalPath: path,
      quad: Quad.full(),
    );

    _draft = draft;
    _setBusy(true);

    try {
      final detected = await _platform.detectInImage(path);

      if (detected == null) {
        throw Exception(
          'Could not detect document edges. Please retake the photo.',
        );
      }

      draft.quad = detected.quad;

      draft.croppedPath = await _platform.cropPerspective(
        draft.originalPath,
        draft.quad!.clamped,
      );

      draft.filter = _sessionFilter;

      draft.filteredPath = _sessionFilter == ScanFilter.original
          ? null
          : await _platform.applyFilter(
              draft.croppedPath!,
              _sessionFilter,
            );

      if (options.confirmAfterCapture) {
        _setStage(ScanStage.crop);
      } else {
        _commitDraft();
        _setStage(ScanStage.camera);
      }
    } catch (e) {
      _error = '$e';
      scannerLog('onCaptured failed: $e');
      _draft = null;
      _setStage(ScanStage.camera);
    } finally {
      _setBusy(false);
    }
  }

  /// Kept for compatibility with the crop editor.
  void updateDraftQuad(Quad quad) {
    final draft = _draft;
    if (draft == null) return;
    draft.quad = quad;

    // A changed quad invalidates the previous crop and filter.
    draft.croppedPath = null;
    draft.filteredPath = null;

    notifyListeners();
  }

  /// Keeps the already processed preview, without cropping it a second time.
  Future<void> keepDraft() async {
    final draft = _draft;
    if (draft == null || _busy) return;

    _error = null;

    if (draft.croppedPath == null) {
      _setBusy(true);
      try {
        draft.croppedPath = await _platform.cropPerspective(
          draft.originalPath,
          (draft.quad ?? Quad.full()).clamped,
        );

        draft.filter = _sessionFilter;

        draft.filteredPath = _sessionFilter == ScanFilter.original
            ? null
            : await _platform.applyFilter(
                draft.croppedPath!,
                _sessionFilter,
              );
      } catch (e) {
        _error = '$e';
        scannerLog('keepDraft failed: $e');
        return;
      } finally {
        _setBusy(false);
      }
    }

    _commitDraft();
    _setStage(ScanStage.camera);
  }

  void retakeDraft() {
    _draft = null;
    _error = null;
    _setStage(ScanStage.camera);
  }

  void _commitDraft() {
    final draft = _draft;
    if (draft == null) return;
    _pages.add(draft);
    _draft = null;
  }

  // --- per-page edits -----------------------------------------------------

  ScannedPage? _pageAt(int index) =>
      (index < 0 || index >= _pages.length) ? null : _pages[index];

  Future<void> recropPage(int index, Quad quad) async {
    final page = _pageAt(index);
    if (page == null) return;
    page.quad = quad;

    await _rebuildPage(
      page,
      cropDirty: true,
      filterDirty: false,
      rotationDirty: false,
    );
  }

  Future<void> setPageFilter(int index, ScanFilter filter) async {
    final page = _pageAt(index);
    if (page == null || page.filter == filter) return;
    page.filter = filter;

    await _rebuildPage(
      page,
      cropDirty: false,
      filterDirty: true,
      rotationDirty: false,
    );
  }

  Future<void> rotatePage(int index, {int by = 1}) async {
    final page = _pageAt(index);
    if (page == null) return;

    page.rotationTurns = (page.rotationTurns + by) % 4;

    await _rebuildPage(
      page,
      cropDirty: false,
      filterDirty: false,
      rotationDirty: true,
    );
  }

  Future<void> _rebuildPage(
    ScannedPage page, {
    required bool cropDirty,
    required bool filterDirty,
    required bool rotationDirty,
  }) async {
    _setBusy(true);
    _error = null;

    try {
      if (cropDirty || page.croppedPath == null) {
        page.croppedPath = await _platform.cropPerspective(
          page.originalPath,
          (page.quad ?? Quad.full()).clamped,
        );
        filterDirty = true;
      }

      if (filterDirty) {
        page.filteredPath = page.filter == ScanFilter.original
            ? null
            : await _platform.applyFilter(
                page.croppedPath!,
                page.filter,
              );
        rotationDirty = true;
      }

      if (rotationDirty) {
        page.rotatedPath = page.rotationTurns % 4 == 0
            ? null
            : await _platform.rotate(
                page.processedPath,
                page.rotationTurns,
              );
      }
    } catch (e) {
      _error = '$e';
      scannerLog('rebuildPage failed: $e');
    } finally {
      _setBusy(false);
    }
  }

  // --- multi-page editing -------------------------------------------------

  void deletePage(int index) {
    if (index < 0 || index >= _pages.length) return;
    _pages.removeAt(index);
    notifyListeners();
  }

  void reorderPages(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _pages.length) return;

    var target = newIndex;
    if (target > oldIndex) target -= 1;

    final page = _pages.removeAt(oldIndex);
    _pages.insert(target.clamp(0, _pages.length), page);
    notifyListeners();
  }

  // --- finish -------------------------------------------------------------

  Future<PaperScanResult> finish() async {
    _commitDraft();
    _setStage(ScanStage.processing);

    final pageResults = _pages
        .map(
          (p) => ScannedPageResult(
            path: p.outputPath,
            originalPath: p.originalPath,
            filter: p.filter,
            rotationTurns: p.rotationTurns,
            quad: p.quad,
          ),
        )
        .toList(growable: false);

    final paths = pageResults
        .map((p) => p.path)
        .toList(growable: false);

    String? pdfPath;

    if (options.outputPdf && paths.isNotEmpty) {
      try {
        pdfPath = await _pdfAssembler(paths);
      } catch (e) {
        scannerLog('buildPdf failed: $e');
        rethrow;
      }
    }

    _setStage(ScanStage.finished);

    return PaperScanResult(
      imagePaths: paths,
      pdfPath: pdfPath,
      pages: pageResults,
    );
  }

  // --- internals ----------------------------------------------------------

  void _setStage(ScanStage stage) {
    if (_disposed) return;
    _stage = stage;
    notifyListeners();
  }

  void _setBusy(bool value) {
    if (_disposed) return;
    _busy = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
