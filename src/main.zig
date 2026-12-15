const std = @import("std");
const Logger = @import("logger").Logger;

// Demo: a subsystem that stores a Logger.Handle.
// Handles expose log/debug/warn/err as real methods , no mixin aliasing,
// no anytype tricks, and NO end(): only the owner who called init() can
// shut the logger down.
pub const FakeSubsystem = struct {
    logger: Logger.Handle,
    hp: u32 = 100,

    fn takeDamage(self: *FakeSubsystem, amount: u32) !void {
        self.hp -|= amount;
        if (self.hp == 0) {
            try self.logger.err("Subsystem died!", .{});
        } else {
            try self.logger.warn("Subsystem took {d} damage, {d} hp left", .{ amount, self.hp });
        }
    }
};

pub fn main(init: std.process.Init) !void {
    // a logger that appends to a file.
    const A_logger = try Logger.init(
        init.io,
        init.minimal.environ,
        std.Io.Dir.cwd(),
        "A_Latest.log",
        .Append,
        .{ .doDedup = false, .mirrorToStdErr = true },
    );
    // a logger that overwrites what was on the file
    const O_logger = try Logger.init(
        init.io,
        init.minimal.environ,
        std.Io.Dir.cwd(),
        "O_Latest.log",
        .Overwrite,
        .{},
    );

    errdefer A_logger.end() catch {};
    errdefer O_logger.end() catch {};

    try A_logger.Log("Im an Append Logger!", .{}, .Log);
    try A_logger.Log("Each time you run me, we two should double!", .{}, .Log);

    try A_logger.Log("Im duplicated 3 times!", .{}, .Log);
    try A_logger.Log("Im duplicated 3 times!", .{}, .Log);
    try A_logger.Log("Im duplicated 3 times!", .{}, .Log);

    try A_logger.Log("Im a Debug Log!", .{}, .Debug);
    try A_logger.Log("Im a Warning Log!", .{}, .Warning);
    try A_logger.Log("Im an Error Log!", .{}, .Error);

    try O_logger.Log("Im an OverWrite Logger! there shall only be 1 me no matter how many times you execute!", .{}, .Log);

    // Handle demo , the subsystem borrows a Handle; it can't end the logger
    var sub = FakeSubsystem{ .logger = A_logger.handle() };
    try sub.takeDamage(30);
    try sub.takeDamage(30);
    try sub.takeDamage(50); // this one kills it -> Error line

    try A_logger.end();
    try O_logger.end();
    return;
}
