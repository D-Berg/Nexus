const std = @import("std");
const assert = std.debug.assert;

pub const Command = union(enum) {
    launch_server,
};

pub fn parse(args: *std.process.ArgIterator) !Command {
    assert(args.skip());

    if (args.next()) |cmd_str| {
        if (std.meta.stringToEnum(std.meta.FieldEnum(Command), cmd_str)) |cmd| switch (cmd) {
            .launch_server => {
                // TODO: not a valid cmd arg
            },
        };
    }

    return .launch_server;
}
