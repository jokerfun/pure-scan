import Flutter
import UIKit
import Vision

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let ocrChannelName = "app.purescan.local_scan/ocr"

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()
    let channel = FlutterMethodChannel(name: ocrChannelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "isAvailable":
        result(true)
      case "recognizeBytes":
        guard
          let args = call.arguments as? [String: Any],
          let typed = args["bytes"] as? FlutterStandardTypedData
        else {
          result(FlutterError(code: "INVALID_ARGS", message: "Empty image bytes", details: nil))
          return
        }
        self?.runVisionOcr(imageData: typed.data, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func runVisionOcr(imageData: Data, result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async {
      guard let uiImage = UIImage(data: imageData), let cgImage = uiImage.cgImage else {
        DispatchQueue.main.async {
          result(FlutterError(code: "DECODE_FAILED", message: "Could not decode image bytes", details: nil))
        }
        return
      }

      let request = VNRecognizeTextRequest { req, error in
        if let error = error {
          DispatchQueue.main.async {
            result(FlutterError(code: "OCR_FAILED", message: error.localizedDescription, details: nil))
          }
          return
        }
        let observations = (req.results as? [VNRecognizedTextObservation]) ?? []
        var blocks: [[String: Any]] = []
        var allLines: [String] = []

        for obs in observations {
          guard let top = obs.topCandidates(1).first else { continue }
          let box = obs.boundingBox
          // Convert Vision bottom-left origin to top-left normalized [0..1] coordinates.
          let left = Double(max(0, min(1, box.origin.x)))
          let right = Double(max(0, min(1, box.origin.x + box.size.width)))
          let topY = Double(max(0, min(1, 1.0 - (box.origin.y + box.size.height))))
          let bottomY = Double(max(0, min(1, 1.0 - box.origin.y)))
          let text = top.string
          allLines.append(text)
          let lineDict: [String: Any] = [
            "text": text,
            "left": left,
            "top": topY,
            "right": right,
            "bottom": bottomY,
            "confidence": Double(top.confidence),
          ]
          blocks.append([
            "text": text,
            "left": left,
            "top": topY,
            "right": right,
            "bottom": bottomY,
            "lines": [lineDict],
          ])
        }

        let payload: [String: Any] = [
          "imageWidth": cgImage.width,
          "imageHeight": cgImage.height,
          "fullText": allLines.joined(separator: "\n"),
          "blocks": blocks,
        ]
        DispatchQueue.main.async {
          result(payload)
        }
      }

      request.recognitionLevel = .accurate
      request.usesLanguageCorrection = true
      if #available(iOS 14.0, *) {
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
      }

      let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
      do {
        try handler.perform([request])
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "OCR_EXCEPTION", message: error.localizedDescription, details: nil))
        }
      }
    }
  }
}
