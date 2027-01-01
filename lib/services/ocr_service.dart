import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/ocr_result.dart';

/// Abstract on-device OCR engine interface (injectable for tests and platform implementations).
abstract class OcrEngine {
  Future<bool> isAvailable();
  Future<OcrPageResult> recognizeBytes(Uint8List imageBytes);
}

/// Platform MethodChannel bridge to bundled offline OCR engines:
/// - Android: statically bundled `com.google.mlkit:text-recognition-chinese` (zero GMS, zero INTERNET)
/// - iOS: built-in Apple Vision `VNRecognizeTextRequest` (zh-Hans, zh-Hant, en-US)
class NativeOfflineOcrEngine implements OcrEngine {
  const NativeOfflineOcrEngine();

  static const MethodChannel _channel =
      MethodChannel('app.purescan.local_scan/ocr');

  @override
  Future<bool> isAvailable() async {
    if (kIsWeb) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('isAvailable');
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<OcrPageResult> recognizeBytes(Uint8List imageBytes) async {
    if (kIsWeb) {
      throw const OcrUnavailableException(
        'Offline native OCR is available on Android and iOS apps.',
      );
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>(
        'recognizeBytes',
        <String, dynamic>{'bytes': imageBytes},
      );
      if (raw is! Map) {
        return const OcrPageResult.empty();
      }
      final map = Map<String, dynamic>.from(raw);
      return OcrPageResult.fromJson({
        ...map,
        'recognizedAt': DateTime.now().toIso8601String(),
      });
    } on MissingPluginException {
      throw const OcrUnavailableException(
        'Native OCR channel is not registered on this platform.',
      );
    } on PlatformException catch (e) {
      throw OcrRecognitionException(e.message ?? e.code);
    }
  }
}

class OcrUnavailableException implements Exception {
  const OcrUnavailableException(this.message);
  final String message;

  @override
  String toString() => message;
}

class OcrRecognitionException implements Exception {
  const OcrRecognitionException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Global facade allowing clean test injection while defaulting to [NativeOfflineOcrEngine].
class OcrService {
  OcrService._();

  static OcrEngine _engine = const NativeOfflineOcrEngine();

  static OcrEngine get engine => _engine;

  @visibleForTesting
  static void setTestEngine(OcrEngine engine) {
    _engine = engine;
  }

  @visibleForTesting
  static void resetEngine() {
    _engine = const NativeOfflineOcrEngine();
  }

  static Future<bool> isAvailable() => _engine.isAvailable();

  static Future<OcrPageResult> recognizePage(Uint8List imageBytes) =>
      _engine.recognizeBytes(imageBytes);
}
