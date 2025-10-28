const std = @import("std");
const root = @import("root");
const sock_path = root.sock_path;

pub fn shutdown(sig: c_int) callconv(.c) void {
    std.debug.print("recieved signal: {d}, shutting down...\n", .{sig});
    std.fs.deleteFileAbsolute(sock_path) catch {};
}

pub fn main() !void {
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
        var client_address: std.net.Address = undefined;
        var client_address_len: std.posix.socklen_t = @sizeOf(std.net.Address);

        const client_sock = try std.posix.accept(listener, &client_address.any, &client_address_len, 0);

        const stream = std.net.Stream{ .handle = client_sock };
        defer stream.close();

        std.debug.print("server: got a connection\n", .{});

        var read_buf: [1024]u8 = undefined;
        var stream_reader = stream.reader(&read_buf);
        const in: *std.Io.Reader = stream_reader.interface();

        var write_buf: [1024]u8 = undefined;
        var stream_writer = stream.writer(&write_buf);
        const out = &stream_writer.interface;

        while (in.takeDelimiter('\n')) |maybe_line| {
            if (maybe_line) |line| {
                try out.print("server: got line: {s}\n", .{line});
                try out.flush();
            } else break;
        } else |err| return err;
    }
}
