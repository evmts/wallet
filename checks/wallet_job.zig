//! Test fixture: run one wallet job exactly as the GUI does and print its outcome as JSON.
const std = @import("std");
const work = @import("work");
pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 9) return error.Usage;
    const action = std.meta.stringToEnum(work.Action, args[1]) orelse return error.Usage;
    var job = work.Job{ .path = args[2], .url = args[3] };
    defer job.arena.deinit();
    try job.start(action, .{ .mode = .trusted, .owner = args[4], .value = args[5], .dest = args[6] }, if (action == .broadcast) .{ .raw = args[7], .txid = args[8], .digest = "", .pubkey = "", .signature = "" } else null);
    job.join();
    // Decimal strings, since JSON numbers would lose precision in JavaScript.
    const tx = if (job.tx) |t| try std.fmt.allocPrint(a, "{s} {s} {d} {d} {d} {d} {d} {s}", .{ t.from, t.to, t.value, t.nonce, t.gas, t.fee, t.tip, t.data() }) else null;
    const out = try std.json.Stringify.valueAlloc(a, .{ .result = job.result, .tx = tx }, .{});
    try std.Io.File.stdout().writeStreamingAll(init.io, out);
}
