const std = @import("std");
const builtin = @import("builtin");
const cli = @import("cli.zig");
const server = @import("server.zig");

const assert = std.debug.assert;

const Allocator = std.mem.Allocator;

var debug_allocator: std.heap.DebugAllocator(.{}) = .init;

pub const sock_path = "/tmp/nxs.sock";

const ghostty_vt = @import("ghostty-vt");

pub fn main() !void {
    const gpa, const is_debug = gpa: {
        break :gpa switch (builtin.mode) {
            .Debug, .ReleaseSafe => .{ debug_allocator.allocator(), true },
            .ReleaseFast, .ReleaseSmall => .{ std.heap.smp_allocator, false },
        };
    };
    defer if (is_debug) {
        const check = debug_allocator.deinit();
        assert(check == .ok);
    };

    var args: std.process.ArgIterator = try .initWithAllocator(gpa);
    defer args.deinit();

    switch (try cli.parse(&args)) {
        .launch_server => {
            if (std.posix.access(sock_path, 0)) {
                std.debug.print("server exists, connecting\n", .{});
                try connectToServer();
            } else |err| {
                std.debug.print("failed to open socket file: {t}\n", .{err});
                switch (try std.posix.fork()) {
                    0 => {
                        _ = try std.posix.setsid();
                        try server.main();
                    },

                    else => |pid| {
                        std.debug.print("server is running on pid: {d}\n", .{pid});
                        try connectToServer();
                    },
                }
            }
        },
    }
}

fn connectToServer() !void {
    std.debug.print("client: connecting to server\n", .{});

    std.Thread.sleep(1 * std.time.ns_per_s);
    const sock = try std.posix.socket(std.posix.AF.UNIX, std.posix.SOCK.STREAM, 0);

    const stream = std.net.Stream{ .handle = sock };
    defer stream.close();
    var addr = try std.net.Address.initUnix("/tmp/nxs.sock");

    try std.posix.connect(sock, &addr.any, addr.getOsSockLen());

    var read_buf: [1024]u8 = undefined;
    var stream_reader = stream.reader(&read_buf);
    const in: *std.Io.Reader = stream_reader.interface();

    var write_buf: [1024]u8 = undefined;
    var stream_writer = stream.writer(&write_buf);
    const out = &stream_writer.interface;

    try out.print("hello from client\n", .{});
    try out.flush();

    if (try in.takeDelimiter('\n')) |resp| {
        std.debug.print("client: {s}\n", .{resp});
    }
    var stdin_buf: [1024]u8 = undefined;
    var stdin_reader = std.fs.File.stdin().reader(&stdin_buf);
    const stdin = &stdin_reader.interface;

    var stdout_buf: [1024]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    const read_thread = try std.Thread.spawn(.{}, readLoop, .{ stdin, out });
    defer read_thread.join();

    const write_thread = try std.Thread.spawn(.{}, readLoop, .{ in, stdout });
    defer write_thread.join();
}

// reads from stdin and writes to server
fn readLoop(in: *std.Io.Reader, out: *std.Io.Writer) !void {
    while (in.stream(out, .unlimited)) |n| {
        _ = n;
        try out.flush();
    } else |err| return err;
}
