import Foundation

enum OLSSError: Error, CustomStringConvertible {
    case usage(String)
    case modelNotFound(URL)
    case modelLoad(URL, underlying: Error)
    case modelMismatch(model: String, item: String, expected: String, found: String)
    /// `blockNumber` starts at 1, as in the progress output.
    case prediction(model: String, blockNumber: Int, underlying: Error)
    case audioRead(URL, underlying: Error)
    case audioWrite(URL, underlying: Error)
    case emptyInput(URL)
    case outputExists(URL)

    var description: String {
        switch self {
        case let .usage(message):
            message
        case let .modelNotFound(url):
            "Model not found: \(url.path)"
        case let .modelLoad(url, error):
            "Cannot load model \(url.path): \(error.localizedDescription)"
        case let .modelMismatch(model, item, expected, found):
            "Model \(model) does not match the spec: \(item): "
                + "expected \(expected), found \(found)"
        case let .prediction(model, blockNumber, error):
            "Prediction failed: model \(model), block \(blockNumber): "
                + error.localizedDescription
        case let .audioRead(url, error):
            "Cannot read audio \(url.path): \(error.localizedDescription)"
        case let .audioWrite(url, error):
            "Cannot write audio \(url.path): \(error.localizedDescription)"
        case let .emptyInput(url):
            "Input is empty: \(url.path)"
        case let .outputExists(url):
            "Output file exists: \(url.path) (use --force to overwrite)"
        }
    }
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}
