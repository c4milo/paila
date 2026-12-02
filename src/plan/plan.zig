//! The plan of a worker (docs/design.md §5 and §6): the schedule, the window, the queue, and the
//! pacer that joins them. The module is pure: each instant is a value that the caller passes, so
//! its tests run on a clock that they control.
pub const constants = @import("constants.zig");

const files = struct {
    pub const schedule = @import("schedule.zig");
    pub const pattern = @import("pattern.zig");
    pub const request_queue = @import("request_queue.zig");
    pub const window = @import("window.zig");
    pub const pacer = @import("pacer.zig");
    pub const pacer_model_test = @import("pacer_model_test.zig");
};

pub const Schedule = files.schedule.Schedule;
pub const Planned = files.schedule.Planned;
pub const Pattern = files.pattern.Pattern;
pub const RequestQueue = files.request_queue.RequestQueue;
pub const QueueEntry = files.request_queue.Entry;
pub const Window = files.window.Window;
pub const Pacer = files.pacer.Pacer;
pub const Send = files.pacer.Send;
pub const Due = files.pacer.Due;
pub const Outcome = files.pacer.Outcome;
pub const Counts = files.pacer.Counts;

test {
    @import("std").testing.refAllDecls(files);
}
