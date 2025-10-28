const std = @import("std");
const builtin = @import("builtin");
const cli = @import("cli.zig");

const assert = std.debug.assert;

const Allocator = std.mem.Allocator;

var debug_allocator: std.heap.DebugAllocator(.{}) = .init;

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
            std.debug.print("launching server\n", .{});
            switch (try std.posix.fork()) {
                0 => {
                    // while (true) {}
                    std.debug.print("server launched, goodbye", .{});
                },
                else => |pid| {
                    std.debug.print("pid of child = {d}\n", .{pid});
                    // while (true) {}
                },
            }
        },
    }
}
