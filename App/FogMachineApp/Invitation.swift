import CoreImage.CIFilterBuiltins
import FogMachine
import SwiftUI

/// A link that brings someone into a group, usually shown as a QR code.
struct Invitation: Identifiable {
    let code: GroupCode
    var id: String { code.text }

    var url: URL {
        var components = URLComponents()
        components.scheme = "fogmachine"
        components.host = "join"
        components.queryItems = [URLQueryItem(name: "code", value: code.text)]
        return components.url!
    }

    static func code(in url: URL) -> GroupCode? {
        guard url.scheme == "fogmachine", url.host() == "join",
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return nil }
        return items.first { $0.name == "code" }?.value.flatMap { GroupCode($0) }
    }

    var qrCode: Image? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
            let image = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return Image(decorative: image, scale: 1).interpolation(.none)
    }
}
