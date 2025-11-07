const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const root = @import("root");
const c = @import("c");
const sock_path = root.sock_path;

const assert = std.debug.assert;

pub fn shutdown(sig: c_int) callconv(.c) void {
    std.debug.print("recieved signal: {d}, shutting down...\n", .{sig});
    std.fs.deleteFileAbsolute(sock_path) catch {};
    std.process.exit(0);
}

var debug_allocator: std.heap.DebugAllocator(.{}) = .init;
pub var log_file: std.Io.File = undefined;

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

    var threaded: Io.Threaded = .init(gpa);
    defer threaded.deinit();

    const io = threaded.io();

    log_file = try Io.Dir.cwd().createFile(io, "log_file.txt", .{ .truncate = true });
    // try log_file.seekFromEnd(0);

    // server should print only to log_file
    try std.posix.dup2(log_file.handle, std.posix.STDIN_FILENO);
    try std.posix.dup2(log_file.handle, std.posix.STDERR_FILENO);
    try std.posix.dup2(log_file.handle, std.posix.STDOUT_FILENO);

    std.debug.print("server launched\n", .{});

    std.posix.sigaction(std.posix.SIG.INT, &.{
        .handler = .{ .handler = shutdown },
        .mask = 0,
        .flags = 0,
    }, null);
    std.posix.sigaction(std.posix.SIG.TERM, &.{
        .handler = .{ .handler = shutdown },
        .mask = 0,
        .flags = 0,
    }, null);

    const listener = try std.posix.socket(std.posix.AF.UNIX, std.posix.SOCK.STREAM, 0);
    defer std.posix.close(listener);

    var addr = try std.net.Address.initUnix(sock_path);

    try std.posix.bind(listener, &addr.any, addr.getOsSockLen());
    defer std.fs.deleteFileAbsolute(sock_path) catch {};

    try std.posix.listen(listener, 128);

    std.debug.print("listeneing on {f}\n", .{addr});

    while (true) {
        defer std.debug.print("client disconnected\n", .{});
        var client_address: std.net.Address = undefined;
        var client_address_len: std.posix.socklen_t = @sizeOf(std.net.Address);

        const client_sock = try std.posix.accept(listener, &client_address.any, &client_address_len, 0);

        const stream = std.net.Stream{ .handle = client_sock };
        defer stream.close();

        var pty_master: std.fs.File = undefined;
        var pty_slave: std.fs.File = undefined;

        const res = c.openpty(&pty_master.handle, &pty_slave.handle, null, null, null);
        std.debug.print("openpty res = {d}\n", .{res});
        std.debug.print("master: {d}, slave: {d}\n", .{ pty_master.handle, pty_slave.handle });

        std.debug.print("server: got a connection\n", .{});

        var read_buf: [1024]u8 = undefined;
        var stream_reader = stream.reader(&read_buf);
        const in: *std.Io.Reader = stream_reader.interface();

        var write_buf: [1024]u8 = undefined;
        var stream_writer = stream.writer(&write_buf);
        const out = &stream_writer.interface;

        // switch (try std.posix.fork()) {
        //     0 => {
        //         _ = try std.posix.setsid(); // start a new session
        //         _ = c.ioctl(pty_slave.handle, c.TIOCSCTTY);
        //
        //         // redirect std to pty_slave
        //         try std.posix.dup2(pty_slave.handle, std.posix.STDIN_FILENO);
        //         try std.posix.dup2(pty_slave.handle, std.posix.STDERR_FILENO);
        //         try std.posix.dup2(pty_slave.handle, std.posix.STDOUT_FILENO);
        //
        //         std.posix.close(pty_master.handle);
        //
        //         std.posix.execveZ("/bin/zsh", &.{"zsh"}, &.{null}) catch {
        //             std.debug.print("execveZ failed\n", .{});
        //         };
        //     },
        //     else => |pid| {
        //         std.debug.print("zsh is running on pid: {d}\n", .{pid});
        //     },
        // }

        var pty_writer = pty_master.writer(&.{});
        var pty_reader = pty_master.reader(&.{});

        const ptw = &pty_writer.interface;
        const ptr = &pty_reader.interface;

        std.debug.print("waiting to recieve from client\n", .{});

        while (in.takeDelimiter('\n')) |maybe_line| {
            if (maybe_line) |line| {
                std.debug.print("server: recieved line: '{s}'\n", .{line});
                try ptw.writeAll(line);
                try ptw.flush();

                var b: [1024]u8 = undefined;
                var data: [1][]u8 = .{b[0..]};
                const n = try ptr.readVec(&data);

                const zsh_data = b[0..n];
                std.debug.print("server recieved from zsh: '{s}'\n", .{zsh_data});

                try out.writeAll(zsh_data);
                try out.flush();
            } else break; //std.debug.print("recieved null\n", .{});
        } else |err| {
            std.debug.print("server: stream error ({t})\n", .{err});
            return err;
        }
    }
}
