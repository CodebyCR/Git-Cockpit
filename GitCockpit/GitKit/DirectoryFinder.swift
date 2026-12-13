//
//  DirectoryFinder.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 30.11.25.
//

import Foundation

public actor DirectoryFinder {
    let fileManager: FileManager
    let lookUpPaths: [URL] = []
    let stream: AsyncThrowingStream<URL, Error>.Continuation

    public init() {
        self.fileManager = FileManager.default
        self.stream = AsyncThrowingStream<URL, Error>.Continuation()
    }

    public func next() async throws -> URL? {
        return nil
    }

    public func add(lookUpPath: URL) {
        self.lookUpPaths.append(lookUpPath)
    }

}

extension DirectoryFinder : AsyncSequence {
    public typealias Element = URL

    public func next() async throws -> Element? {
        return nil
    }

}

import Playgrounds

#Playground("DirectoryFinder Example") {
    let finder = DirectoryFinder()
    for( await directory in finder.stream {
        print("Found directory: \(directory.path)")
    }

    finder.add(lookUpPath: URL(fileURLWithPath: "/path/to/search"))
    finder.add(lookUpPath: URL(fileURLWithPath: "/another/path/to/search"))


}
