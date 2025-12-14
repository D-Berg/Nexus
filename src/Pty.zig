const std = @import("std");
const builting = @import("builtin");
const Io = std.Io;

const Pty = @This();

master: std.Io.File,
slave: std.Io.File,

pub fn open(io: Io) !Pty {
    return switch (builting.target.os.tag) {
        .linux => openptyLinux(io),
        .macos, .freebsd, .netbsd, .openbsd => {
            var master_fd: std.c.fd_t = undefined;
            var slave_fd: std.c.fd_t = undefined;
            if (openpty(&master_fd, &slave_fd, null, null, null) != 0) {
                return error.FailedToOpenPty;
            }

            return .{
                .master = .{ .handle = master_fd },
                .slave = .{ .handle = slave_fd },
            };
        },
        else => @compileError("Unsupported OS"),
    };
}

pub fn close(self: Pty, io: Io) void {
    self.master.close(io);
    self.slave.close(io);
}

// https://git.musl-libc.org/cgit/musl/tree/src/misc/openpty.c
fn openptyLinux(io: Io) !Pty {
    const master = try Io.Dir.cwd().openFile(io, "/dev/ptmx", .{
        .allow_ctty = false,
        .mode = .read_write,
    });
    errdefer master.close(io);

    var n: c_int = 0;
    if (std.os.linux.ioctl(master.handle, std.c.T.IOCSPTLCK, @intFromPtr(&n)) != 0 or
        std.os.linux.ioctl(master.handle, std.c.T.IOCGPTN, @intFromPtr(&n)) != 0)
    {
        return error.FailedIOCTL;
    }

    var buf: [20]u8 = undefined;
    const slave_path = try std.fmt.bufPrint(&buf, "/dev/pts/{d}", .{n});
    const slave = try Io.Dir.cwd().openFile(io, slave_path, .{
        .mode = .read_write,
        .allow_ctty = false,
    });

    return .{ .master = master, .slave = slave };
}

extern fn openpty(
    amaster: *std.c.fd_t,
    aslave: *std.c.fd_t,
    name: [*c]u8,
    termios: ?*const std.c.termios,
    winsize: ?*const std.c.winsize,
) c_int;
