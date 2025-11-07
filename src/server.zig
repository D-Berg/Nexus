const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const common = @import("common.zig");
const log = std.log.scoped(.server);
const sock_path = common.sock_path;

const assert = std.debug.assert;

// pub fn shutdown(sig: c_int) callconv(.c) void {
//     std.debug.print("recieved signal: {d}, shutting down...\n", .{sig});
//     std.fs.deleteFileAbsolute(sock_path) catch {};
//     std.process.exit(0);
// }

var debug_allocator: std.heap.DebugAllocator(.{}) = .init;
pub var log_file: std.Io.File = undefined;

pub fn main() !void {
    log.info("server started", .{});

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

    // std.posix.sigaction(std.posix.SIG.INT, &.{
    //     .handler = .{ .handler = shutdown },
    //     .mask = 0,
    //     .flags = 0,
    // }, null);
    // std.posix.sigaction(std.posix.SIG.TERM, &.{
    //     .handler = .{ .handler = shutdown },
    //     .mask = 0,
    //     .flags = 0,
    // }, null);

    // const tmp = try std.fs.createFileAbsolute(sock_path, .{});
    // tmp.close();
    var addr = try Io.net.UnixAddress.init(sock_path);

    var server = try addr.listen(io, .{});
    defer server.deinit(io);

    log.debug("listeneing on {s}\n", .{addr.path});

    while (true) {
        defer log.debug("client disconnected", .{});

        const stream = try server.accept(io);
        defer stream.close(io);

        log.info("got connection", .{});

        // var pty_master: std.fs.File = undefined;
        // var pty_slave: std.fs.File = undefined;

        // const res = c.openpty(&pty_master.handle, &pty_slave.handle, null, null, null);
        // log.debug("openpty res = {d}", .{res});
        // log.debug("master: {d}, slave: {d}", .{ pty_master.handle, pty_slave.handle });
        //
        // log.debug("server: got a connection", .{});
        //
        var read_buf: [1024]u8 = undefined;
        var stream_reader = stream.reader(io, &read_buf);
        const in = &stream_reader.interface;

        var write_buf: [1024]u8 = undefined;
        var stream_writer = stream.writer(io, &write_buf);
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

        // var pty_writer = pty_master.writer(&.{});
        // var pty_reader = pty_master.reader(&.{});

        // const ptw = &pty_writer.interface;
        // const ptr = &pty_reader.interface;

        log.debug("waiting to recieve from client", .{});

        var aw = std.Io.Writer.Allocating.init(gpa);
        defer aw.deinit();

        while (in.take(@sizeOf(u32))) |len_bytes| {
            const message_len: u32 = std.mem.bytesToValue(u32, len_bytes[0..]);

            log.debug("message is {d} bytes", .{message_len});

            try in.streamExact(&aw.writer, message_len);

            const message = aw.writer.buffered();

            try out.print("you sent: {s}", .{message});
            try out.flush();

            aw.clearRetainingCapacity();
        } else |err| {
            log.err("read error ({t})", .{err});
            return err;
        }
        // while (in.takeDelimiter('\n')) |maybe_line| {
        //     if (maybe_line) |line| {
        //         log.debug("server: recieved line: '{s}'", .{line});
        //         // try ptw.writeAll(line);
        //         // try ptw.flush();
        //
        //         // var b: [1024]u8 = undefined;
        //         // var data: [1][]u8 = .{b[0..]};
        //         // const n = try ptr.readVec(&data);
        //
        //         // const zsh_data = b[0..n];
        //         // std.debug.print("server recieved from zsh: '{s}'\n", .{zsh_data});
        //
        //         try out.print("you sent: {s}\n", .{line});
        //         try out.flush();
        //     } else {
        //         log.debug("recieved null\n", .{});
        //         break;
        //     }
        // } else |err| {
        //     log.err("read error ({t})", .{err});
        //     return err;
        // }
    }
}
