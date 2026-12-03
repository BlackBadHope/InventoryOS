import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';

class OcrCaptureResult {
  const OcrCaptureResult({
    required this.recognizedText,
    required this.lines,
    required this.usedDesktopFallback,
    this.imagePath,
  });

  final String? imagePath;
  final String recognizedText;
  final List<String> lines;
  final bool usedDesktopFallback;
}

class OcrCaptureService {
  OcrCaptureService({ImagePicker? picker}) : _picker = picker ?? ImagePicker();

  final ImagePicker _picker;

  bool get supportsOnDeviceMlKit {
    if (kIsWeb) return false;
    return Platform.isAndroid || Platform.isIOS;
  }

  /// Captures or picks an image and runs on-device ML Kit text recognition on Android/iOS.
  /// On Windows/desktop, gracefully attaches the picked image and signals manual edit fallback.
  Future<OcrCaptureResult?> captureAndRecognize({
    ImageSource source = ImageSource.gallery,
  }) async {
    final effectiveSource =
        supportsOnDeviceMlKit ? source : ImageSource.gallery;
    final XFile? file = await _picker.pickImage(source: effectiveSource);
    if (file == null) return null;

    if (!supportsOnDeviceMlKit) {
      return OcrCaptureResult(
        imagePath: file.path,
        recognizedText: '',
        lines: const [],
        usedDesktopFallback: true,
      );
    }

    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final inputImage = InputImage.fromFilePath(file.path);
      final recognized = await recognizer.processImage(inputImage);
      final lines = <String>[
        for (final block in recognized.blocks)
          for (final line in block.lines)
            if (line.text.trim().isNotEmpty) line.text.trim(),
      ];
      return OcrCaptureResult(
        imagePath: file.path,
        recognizedText: recognized.text.trim(),
        lines: lines,
        usedDesktopFallback: false,
      );
    } finally {
      await recognizer.close();
    }
  }
}