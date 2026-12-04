//===----------------------------------------------------------------------===//
//
// This source file is part of the asroutes project.
//
// Copyright (c) 2026 Craig A. Munro
//
// Licensed under the Apache License, Version 2.0.
// See the LICENSE file for details.
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

import NIOCore
import NIOPosix
import Testing

// CHANGE: The CLI owns a small loopback script for output tests, not a dependency on
// the query library's test harness. Unlisted queries fail instead of silently succeeding.
enum ScriptedCLIPeer {
    static func frame(_ text: String) -> String {
        let payload = text + "\n"
        return "A\(payload.utf8.count)\n\(payload)C\n"
    }

    static func run(replies: [String: String], _ body: (Int) async throws -> Void) async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        var listener: Channel?
        do {
            let channel = try await ServerBootstrap(group: group)
                .childChannelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.addHandler(Handler(replies: replies))
                    }
                }
                .bind(host: "127.0.0.1", port: 0).get()
            listener = channel
            let port = try #require(channel.localAddress?.port)
            try await body(port)
            try await channel.close().get()
        } catch {
            try? await listener?.close().get()
            try? await group.shutdownGracefully()
            throw error
        }
        try await group.shutdownGracefully()
    }

    private final class Handler: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer

        private let replies: [String: String]
        private var input = ByteBuffer()

        init(replies: [String: String]) {
            self.replies = replies
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            var chunk = unwrapInboundIn(data)
            input.writeBuffer(&chunk)
            while let end = input.readableBytesView.firstIndex(of: 10) {
                let count = end - input.readerIndex
                guard let command = input.readString(length: count) else {
                    context.close(promise: nil)
                    return
                }
                input.moveReaderIndex(forwardBy: 1)
                let reply: String
                switch command {
                case "!!": continue
                case "!n asroutes", "!sDEFAULT,ALT": reply = "C\n"
                case "!s-lc": reply = ScriptedCLIPeer.frame("DEFAULT,ALT")
                case "!q":
                    context.close(promise: nil)
                    return
                default: reply = replies[command] ?? "F unexpected test command\n"
                }
                context.writeAndFlush(NIOAny(context.channel.allocator.buffer(string: reply)), promise: nil)
            }
            input.discardReadBytes()
        }
    }
}
