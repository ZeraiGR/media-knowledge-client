import Foundation

@main
struct Worker {
    static func main() async {
        guard CommandLine.arguments.count == 3 else { exit(2) }
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let weights = URL(fileURLWithPath: CommandLine.arguments[2])
        var bytes = 0
        do {
            try await recognize(source, weights: weights) { ms in
                print(ms)
                fflush(stdout)
            } receive: { start, _, text in
                let data = try JSONSerialization.data(withJSONObject: ["ms": start, "name": text])
                bytes += data.count
                guard bytes <= 1024 * 1024 else { throw RecognitionError.failed }
                FileHandle.standardOutput.write(data + Data([10]))
            }
        } catch RecognitionError.empty {
            exit(3)
        } catch RecognitionError.noTrack {
            exit(4)
        } catch {
            exit(1)
        }
    }
}
