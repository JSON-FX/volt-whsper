import Foundation

final class MockURLProtocol: URLProtocol {
    /// (statusCode, body). Set before each test. Also captures the last request.
    nonisolated(unsafe) static var response: (Int, Data)?
    nonisolated(unsafe) static var lastRequestBody: Data?
    nonisolated(unsafe) static var lastRequest: URLRequest?

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        MockURLProtocol.lastRequest = request
        // URLProtocol strips httpBody into httpBodyStream; read it back.
        if let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            let bufSize = 1024
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufSize)
            while stream.hasBytesAvailable {
                let read = stream.read(buffer, maxLength: bufSize)
                if read > 0 { data.append(buffer, count: read) } else { break }
            }
            buffer.deallocate(); stream.close()
            MockURLProtocol.lastRequestBody = data
        } else {
            MockURLProtocol.lastRequestBody = request.httpBody
        }

        let (code, body) = MockURLProtocol.response ?? (200, Data())
        let http = HTTPURLResponse(url: request.url!, statusCode: code,
                                   httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
