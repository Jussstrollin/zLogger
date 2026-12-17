# Zig Logger

A log-to-file module for Zig. Timestamps every line, supports `.Append` /
`.Overwrite` modes, dedup, stderr mirroring, and a `Handle` type so
subsystems can log without owning the logger's lifecycle.

Exists because every one of my project kept reinventing the same 60-line logger.

## Usage

```zig
const std = @import("std");
const Logger = @import("logger").Logger;

pub fn main(init: std.process.Init) !void {
    const lgr = try Logger.init(
        init.io,
        init.minimal.environ,
        std.Io.Dir.cwd(),
        "latest.log",
        .Overwrite,                  // or .Append
        .{},                         // LogOptions: doDedup, mirrorToStdErr, ...
    );
    defer lgr.end() catch {};

    try lgr.Log("hello {s}", .{"world"}, .Log);   // .Log .Debug .Warning .Error

    // Hand a Handle to subsystems — they can log but can't end() it
    var sub = Subsystem{ .logger = lgr.handle() };
}
```

`main.zig` has the full demo including the `Handle` pattern.
