const std = @import("std");
const assert = std.debug.assert;
const build_options = @import("build_options");

const Error = error{
    FailedToParse,
};

pub const Command = union(enum) {
    launch_server,
    version: []const u8,
};

const ArgIterator = struct {
    args: []const []const u8,
    idx: usize = 0,

    fn next(self: *ArgIterator) ?[]const u8 {
        if (self.idx >= self.args.len) return null;
        const arg = self.args[self.idx];
        self.idx += 1;
        return arg;
    }

    fn skip(self: *ArgIterator) bool {
        if (self.idx >= self.args.len) return false;
        self.idx += 1;
        return true;
    }
};

pub fn parse(args: []const []const u8, diag: ?*Diagnostics) !Command {
    var it: ArgIterator = .{ .args = args };
    assert(it.skip());

    if (it.next()) |cmd_str| {
        if (std.mem.eql(u8, cmd_str, "version")) {
            return .{ .version = build_options.version };
        }
        if (diag) |d| d.print("Unknown argument '{s}'", .{cmd_str}) catch {};
        return error.FailedToParse;
    }

    return .launch_server;
}

/// Only allocates if an error occurs
pub const Diagnostics = struct {
    gpa: std.mem.Allocator,
    state: std.heap.ArenaAllocator.State,
    err_messages: std.ArrayList([]const u8),

    pub fn init(gpa: std.mem.Allocator) Diagnostics {
        var arena_impl: std.heap.ArenaAllocator = .init(gpa);
        return .{
            .gpa = gpa,
            .state = arena_impl.state,
            .err_messages = .empty,
        };
    }

    pub fn deinit(self: *Diagnostics) void {
        var arena_impl = self.state.promote(self.gpa);
        arena_impl.deinit();
    }

    pub fn print(self: *Diagnostics, comptime fmt: []const u8, args: anytype) !void {
        var arena_impl = self.state.promote(self.gpa);
        defer self.state = arena_impl.state;

        const arena = arena_impl.allocator();

        try self.err_messages.ensureUnusedCapacity(arena, 1);

        self.err_messages.appendAssumeCapacity(try std.fmt.allocPrint(arena, fmt, args));
    }

    pub fn format(
        self: Diagnostics,
        writer: *std.Io.Writer,
    ) std.Io.Writer.Error!void {
        _ = self;
        _ = writer;

        @panic("TODO");
    }
};
