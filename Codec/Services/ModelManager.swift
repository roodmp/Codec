import Foundation
import Combine

// MARK: - Model definitions

struct ModelInfo: Identifiable, Equatable {
    let id: String           // e.g. "base.en"
    let displayName: String  // e.g. "Base"
    let fileName: String     // e.g. "ggml-base.en.bin"
    let downloadURL: URL
    let sizeDescription: String
    let speedLabel: String
    let qualityLabel: String
    let recommended: Bool

    var subtitle: String {
        switch id {
        case "tiny.en":   return "Fastest — basic accuracy, best for short notes (\(sizeDescription))"
        case "base.en":   return "Fast — good accuracy for most meetings (\(sizeDescription))"
        case "small.en":  return "Balanced — better accuracy, slightly slower (\(sizeDescription))"
        case "medium.en": return "Slower — strong accuracy for complex speech (\(sizeDescription))"
        case "large-v3":  return "Slowest — highest accuracy, resource intensive (\(sizeDescription))"
        default:          return "\(speedLabel) · \(qualityLabel) · \(sizeDescription)"
        }
    }
}

// MARK: - Manager

class ModelManager: ObservableObject {
    /// All models that can be downloaded
    let availableModels: [ModelInfo] = [
        ModelInfo(
            id: "tiny.en",
            displayName: "Tiny",
            fileName: "ggml-tiny.en.bin",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.en.bin")!,
            sizeDescription: "~75 MB",
            speedLabel: "Fastest",
            qualityLabel: "Basic",
            recommended: false
        ),
        ModelInfo(
            id: "base.en",
            displayName: "Base",
            fileName: "ggml-base.en.bin",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin")!,
            sizeDescription: "~142 MB",
            speedLabel: "Fast",
            qualityLabel: "Good",
            recommended: true
        ),
        ModelInfo(
            id: "small.en",
            displayName: "Small",
            fileName: "ggml-small.en.bin",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en.bin")!,
            sizeDescription: "~466 MB",
            speedLabel: "Medium",
            qualityLabel: "Better",
            recommended: false
        ),
        ModelInfo(
            id: "medium.en",
            displayName: "Medium",
            fileName: "ggml-medium.en.bin",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium.en.bin")!,
            sizeDescription: "~1.5 GB",
            speedLabel: "Slow",
            qualityLabel: "Great",
            recommended: false
        ),
        ModelInfo(
            id: "large-v3",
            displayName: "Large v3",
            fileName: "ggml-large-v3.bin",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3.bin")!,
            sizeDescription: "~3.1 GB",
            speedLabel: "Slowest",
            qualityLabel: "Best",
            recommended: false
        ),
    ]

    /// Per-model download progress (0.0–1.0), only present while downloading
    @Published var downloadProgress: [String: Double] = [:]
    /// Which models are actively downloading
    @Published var isDownloading: [String: Bool] = [:]
    /// Latest download error per model
    @Published var downloadError: [String: String] = [:]

    // MARK: - Storage

    var modelsDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = appSupport.appendingPathComponent("Codec/models")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func localURL(for model: ModelInfo) -> URL {
        modelsDirectory.appendingPathComponent(model.fileName)
    }

    func isDownloaded(_ model: ModelInfo) -> Bool {
        FileManager.default.fileExists(atPath: localURL(for: model).path)
    }

    // MARK: - Download

    private var downloadTasks: [String: URLSessionDownloadTask] = [:]

    func downloadModel(_ model: ModelInfo, whisperService: WhisperService) {
        guard !isDownloaded(model), isDownloading[model.id] != true else { return }

        DispatchQueue.main.async {
            self.isDownloading[model.id] = true
            self.downloadProgress[model.id] = 0
            self.downloadError.removeValue(forKey: model.id)
        }

        let destURL = localURL(for: model)

        let delegate = DownloadDelegate(
            onProgress: { [weak self] progress in
                DispatchQueue.main.async { self?.downloadProgress[model.id] = progress }
            },
            onComplete: { [weak self] tmpURL, error in
                guard let self = self else { return }
                if let tmpURL = tmpURL, error == nil {
                    do {
                        if FileManager.default.fileExists(atPath: destURL.path) {
                            try FileManager.default.removeItem(at: destURL)
                        }
                        try FileManager.default.moveItem(at: tmpURL, to: destURL)
                        DispatchQueue.main.async {
                            self.isDownloading[model.id] = false
                            self.downloadProgress.removeValue(forKey: model.id)
                            self.downloadTasks.removeValue(forKey: model.id)
                            // Auto-select if no model is currently active
                            if whisperService.modelPath.isEmpty || !whisperService.modelExists {
                                whisperService.modelPath = destURL.path
                            }
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.isDownloading[model.id] = false
                            self.downloadProgress.removeValue(forKey: model.id)
                            self.downloadError[model.id] = error.localizedDescription
                        }
                    }
                } else {
                    let errMsg = (error as? NSError)?.localizedDescription ?? "Download failed"
                    DispatchQueue.main.async {
                        self.isDownloading[model.id] = false
                        self.downloadProgress.removeValue(forKey: model.id)
                        if !(error?.localizedDescription.contains("cancelled") ?? false) {
                            self.downloadError[model.id] = errMsg
                        }
                    }
                }
            }
        )

        let config = URLSessionConfiguration.default
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = session.downloadTask(with: model.downloadURL)
        downloadTasks[model.id] = task
        task.resume()
    }

    func cancelDownload(_ model: ModelInfo) {
        downloadTasks[model.id]?.cancel()
        downloadTasks.removeValue(forKey: model.id)
        DispatchQueue.main.async {
            self.isDownloading[model.id] = false
            self.downloadProgress.removeValue(forKey: model.id)
        }
    }

    func deleteModel(_ model: ModelInfo, whisperService: WhisperService) {
        try? FileManager.default.removeItem(at: localURL(for: model))
        // Clear modelPath if it pointed to the deleted file
        if whisperService.modelPath == localURL(for: model).path {
            whisperService.modelPath = ""
        }
    }
}

// MARK: - URLSession download delegate

private class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let onProgress: (Double) -> Void
    let onComplete: (URL?, Error?) -> Void

    init(onProgress: @escaping (Double) -> Void, onComplete: @escaping (URL?, Error?) -> Void) {
        self.onProgress = onProgress
        self.onComplete = onComplete
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        onComplete(location, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error { onComplete(nil, error) }
    }
}
