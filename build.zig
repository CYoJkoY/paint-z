const std = @import("std");

pub fn build(builder: *std.Build) void {
    const target = builder.standardTargetOptions(.{});
    const optimize = builder.standardOptimizeOption(.{});
    const package = @import("build.zig.zon");
    const core = builder.addModule("paintz", .{
        .root_source_file = builder.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const build_options = builder.addOptions();
    build_options.addOption([]const u8, "version", package.version);
    const frontend_module = builder.createModule(.{
        .root_source_file = builder.path("src/frontend.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "paintz", .module = core }},
    });
    const executable = builder.addExecutable(.{
        .name = "paint-z",
        .root_module = builder.createModule(.{
            .root_source_file = builder.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "paintz", .module = core }, .{ .name = "frontend", .module = frontend_module }, .{ .name = "build_options", .module = build_options.createModule() } },
        }),
    });
    builder.installArtifact(executable);
    const run = builder.addRunArtifact(executable);
    run.addPassthruArgs();
    builder.step("run", "Run the paint-z command line editor").dependOn(&run.step);
    const tests = builder.addRunArtifact(builder.addTest(.{ .root_module = core }));
    const cli_tests = builder.addRunArtifact(builder.addTest(.{ .root_module = executable.root_module }));
    const test_step = builder.step("test", "Run core and command tests with leak detection");
    test_step.dependOn(&tests.step);
    test_step.dependOn(&cli_tests.step);
    const frontend_tests = builder.addRunArtifact(builder.addTest(.{ .root_module = frontend_module }));
    test_step.dependOn(&frontend_tests.step);
    const wasm_optimize = builder.option(std.builtin.Optimize, "wasm-optimize", "Browser WebAssembly optimization mode; fast disables runtime safety checks") orelse .fast;
    const wasm_target = builder.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const wasm_core = builder.createModule(.{
        .root_source_file = builder.path("src/root.zig"),
        .target = wasm_target,
        .optimize = wasm_optimize,
    });
    const wasm_frontend = builder.createModule(.{
        .root_source_file = builder.path("src/frontend.zig"),
        .target = wasm_target,
        .optimize = wasm_optimize,
        .imports = &.{.{ .name = "paintz", .module = wasm_core }},
    });
    const wasm = builder.addExecutable(.{
        .name = "paint-z",
        .root_module = builder.createModule(.{
            .root_source_file = builder.path("src/web.zig"),
            .target = wasm_target,
            .optimize = wasm_optimize,
            .imports = &.{ .{ .name = "paintz", .module = wasm_core }, .{ .name = "frontend", .module = wasm_frontend } },
        }),
    });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    wasm.export_memory = true;
    wasm.stack_size = 4 * 1024 * 1024;
    const web_step = builder.step("web", "Build the browser editor and Zig WebAssembly core");
    web_step.dependOn(&builder.addInstallFileWithDir(wasm.getEmittedBin(), .{ .custom = "web" }, "paint-z.wasm").step);
    inline for (.{ "index.html", "app.js", "curve-editor.js", "history-layout.js", "histogram.js", "selection-outline.js", "style.css", "preview-worker.js" }) |file| {
        web_step.dependOn(&builder.addInstallFileWithDir(builder.path("web/" ++ file), .{ .custom = "web" }, file).step);
    }
}
