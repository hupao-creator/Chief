import CryptoKit
import Foundation

struct Sample: Encodable {
    let name: String
    let bytes: Int
    let sourceSHA256: String
    let blocksSHA256: String
    let parseMs: [Double]
}

func digest(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
}

func sample(_ name: String, _ source: String) -> Sample {
    // Hash the whole tree outside the timed interval. Both binaries use the same
    // Swift toolchain and module name so their reflection includes identical types.
    let blocks = MarkdownParser.parse(source).blocks
    var elapsed: [Double] = []
    for _ in 0..<5 {
        let start = DispatchTime.now().uptimeNanoseconds
        let document = MarkdownParser.parse(source)
        let end = DispatchTime.now().uptimeNanoseconds
        precondition(document.blocks == blocks)
        elapsed.append(Double(end - start) / 1_000_000)
    }
    return Sample(name: name, bytes: source.utf8.count, sourceSHA256: digest(source),
                  blocksSHA256: digest(String(reflecting: blocks)), parseMs: elapsed)
}

var samples: [Sample] = []
let line = "This paragraph explains how to verify the updated release with a local tool."
for count in [32, 64, 128, 256] {
    let lines = Array(repeating: line, count: count)
    let prefix = "See the release note[^release].\n\n[^release]: Version details.\n"
    samples.append(sample("lazy-footnote-\(count)", prefix + lines.joined(separator: "\n")))
    samples.append(sample("indented-footnote-\(count)", prefix + lines.map { "    " + $0 }.joined(separator: "\n")))
}
for size in [512, 1_024, 2_048] {
    let token = "ZGVtbyB2YWx1ZSBmb3IgZXhhbXBsZQ"
    let prose = "A short word in our sample output. "
    let opaque = String(String(repeating: token, count: size / token.count + 1).prefix(size))
    let words = String(String(repeating: prose, count: size / prose.count + 1).prefix(size))
    samples.append(sample("opaque-\(size)", opaque))
    samples.append(sample("fenced-\(size)", "```text\n" + opaque + "\n```"))
    samples.append(sample("prose-\(size)", words))
}

let reviews = (1...12).map { index in
    """
    ## Package review \(index)

    The [release manifest](https://example.test/releases/\(index)) lists the files. Compare the published SHA with the local result. Contact release+review@example.test or check WWW.example.test/status.

    | Package | File | Owner |
    | --- | --- | --- |
    | Core | `Sources/Core.swift` | [Compiler team](https://example.test/team/core) |
    | Interface | [Buttons](https://example.test/ui/é) | [UI team](https://example.test/team/ui) |

    - Run the documented verification command.
    - Record the configuration and the exit status.

    ```text
    artifact: 0123456789abcdef
    dashboard: https://example.test/build/\(index)
    ```

    The report preserves both links[^evidence-\(index)] and the raw output[^log-\(index)].

    [^evidence-\(index)]: The release owner reviewed the first link.
    A second reviewer checked the file bytes.
    Both reviewers used the same manifest.
    [^log-\(index)]: Keep the corresponding output.
        Indented output agrees with the final status.

    > The package is ready for review.
    """
}
samples.append(sample("mixed-execution-review", reviews.joined(separator: "\n\n")))

let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
print(String(decoding: try encoder.encode(samples), as: UTF8.self))
