import Foundation

let usage = """
Usage: olss [options] <audio>

Modes:
  --mode main       6 stems from a mix (default)                       Logic model 0
  --mode drums      6 drum stems from a drum track                     Logic model 1
  --mode combined   6 stems, then 6 drum stems from the drums stem     Logic model 2

Options:
  -o, --output <dir>       Output directory (default: ./<input-name>_stems)
  --framework <path>       MAMLStemSplitter.framework path (uses Logic's by default)
  --force                  Overwrite existing output files
  -h, --help               Show help and usage info
"""

enum SplitMode: String {
    case main, drums, combined
}

struct Options {
    var inputURL: URL
    var outputURL: URL
    var splitMode: SplitMode
    var splitterFrameworkURL: URL
    var force: Bool

    static let defaultFrameworkURL = URL(fileURLWithPath:
        "/Applications/Logic Pro.app/Contents/Frameworks/MAMLStemSplitter.framework")
}

enum Command {
    case help
    case run(Options)
}

func parseCommand(_ args: [String]) throws -> Command {
    var input: URL?
    var output: URL?
    var mode = SplitMode.main
    var framework: URL?
    var force = false

    var i = 0
    func value(_ flag: String) throws -> String {
        i += 1
        guard i < args.count else { throw OLSSError.usage("Missing value for \(flag)") }
        return args[i]
    }
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "-h", "--help":
            return .help
        case "--mode":
            let v = try value(arg)
            guard let m = SplitMode(rawValue: v) else {
                throw OLSSError.usage("Unknown mode: \(v)")
            }
            mode = m
        case "-o", "--output":
            output = try URL(fileURLWithPath: value(arg), isDirectory: true)
        case "--framework":
            framework = try URL(fileURLWithPath: value(arg), isDirectory: true)
        case "--force":
            force = true
        default:
            guard !arg.hasPrefix("-") else { throw OLSSError.usage("Unknown option: \(arg)") }
            guard input == nil else { throw OLSSError.usage("More than one input: \(arg)") }
            input = URL(fileURLWithPath: arg)
        }
        i += 1
    }

    guard let input else { throw OLSSError.usage("No input file") }
    let name = input.deletingPathExtension().lastPathComponent
    return .run(Options(
        inputURL: input,
        outputURL: output ?? URL(fileURLWithPath: "\(name)_stems", isDirectory: true),
        splitMode: mode,
        splitterFrameworkURL: framework ?? Options.defaultFrameworkURL,
        force: force
    ))
}

func formatElapsed(since start: Date) -> String {
    String(format: "%.1f s", Date().timeIntervalSince(start))
}

func modelURL(_ spec: ModelSpec, framework: URL) -> URL {
    framework.appendingPathComponent("Versions/A/Resources/\(spec.modelName)")
}

/// Runs one model on `audio` and writes one file for each stem into `directory`. The caller
/// deletes the files on an error (`Staging`).
func runModel(_ spec: ModelSpec, audio: StereoBuffer, directory: URL, framework: URL) throws {
    let files = spec.outputStems.map { directory.appendingPathComponent($0.fileName) }

    let loadStart = Date()
    let model = try StemModel(url: modelURL(spec, framework: framework), spec: spec)
    print("Loaded model '\(spec.modelName)' in \(formatElapsed(since: loadStart)).")

    var blockStart = Date()
    try separate(audio, model: model, files: files) { blockNumber, blockCount in
        print("Processed block \(blockNumber)/\(blockCount) in "
            + "\(formatElapsed(since: blockStart)).")
        blockStart = Date()
    }
}

func run(_ options: Options) throws {
    let specs: [ModelSpec] = switch options.splitMode {
    case .main: [.sixStem]
    case .drums: [.drums]
    case .combined: [.sixStem, .drums]
    }

    // Check the models, the output files and the input before any work, so that an error does
    // not leave an empty output directory or stop combined mode after the first model.
    for spec in specs {
        let url = modelURL(spec, framework: options.splitterFrameworkURL)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw OLSSError.modelNotFound(url)
        }
    }

    // With --force, the files are replaced only at the end, so an interrupted run keeps the old
    // files.
    let fileNames = specs.flatMap { $0.outputStems.map(\.fileName) }
    if !options.force {
        for name in fileNames {
            let url = options.outputURL.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                throw OLSSError.outputExists(url)
            }
        }
    }

    var audio = try AudioFile.decode(options.inputURL)

    try FileManager.default.createDirectory(at: options.outputURL, withIntermediateDirectories: true)

    let staging = try StagingDirectory(options.outputURL)
    do {
        for (index, spec) in specs.enumerated() {
            if index > 0 {
                // Combined mode: as Logic, read the drums stem back from disk.
                let drumsURL = staging.url.appendingPathComponent(Stem.drums.fileName)
                audio = try AudioFile.decode(drumsURL)
            }

            let duration = String(format: "%.2f s", Double(audio.count) / ModelSpec.sampleRate)
            print("Input is \(duration) (\(audio.count) samples).")

            try runModel(spec, audio: audio, directory: staging.url,
                         framework: options.splitterFrameworkURL)
        }

        try staging.commit(fileNames, to: options.outputURL, replace: options.force)
    } catch {
        staging.discard()
        throw error
    }
}

do {
    switch try parseCommand(Array(CommandLine.arguments.dropFirst())) {
    case .help:
        print(usage)
    case let .run(options):
        try run(options)
        print("Done!")
    }
} catch let error as OLSSError {
    printError("Error: \(error)")

    if case .usage = error {
        printError("\n\(usage)")
        exit(2)
    }

    exit(1)
} catch {
    printError("Error: \(error.localizedDescription)")
    exit(1)
}
