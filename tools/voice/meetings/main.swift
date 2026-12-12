import Foundation

while let request = readLine() {
    do {
        let response = try await AppleFoundationModel.generate(request)
        print(response)
    } catch {
        let data = try JSONEncoder().encode(["error": String(describing: error)])
        print(String(decoding: data, as: UTF8.self))
    }
    fflush(stdout)
}
