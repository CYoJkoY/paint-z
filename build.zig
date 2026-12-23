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
    const library = builder.addLibrary(.{
        .name = "paintz",
        .linkage = .dynamic,
        .root_module = builder.createModule(.{
            .root_source_file = builder.path("src/c_api.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "paintz", .module = core }, .{ .name = "frontend", .module = frontend_module }, .{ .name = "build_options", .module = build_options.createModule() } },
        }),
    });
    builder.installArtifact(library);
    builder.installFile("include/paint-z.h", "include/paint-z.h");
    const abi_test = builder.addExecutable(.{ .name = "c-abi-test", .root_module = builder.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }) });
    abi_test.root_module.addCSourceFile(.{ .file = builder.path("tests/c_api.c"), .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" } });
    abi_test.root_module.addIncludePath(builder.path("include"));
    abi_test.root_module.linkLibrary(library);
    const abi_run = builder.addRunArtifact(abi_test);
    test_step.dependOn(&abi_run.step);
    const api_translate = builder.addTranslateC(.{
        .root_source_file = builder.path("include/paint-z.h"),
        .target = target,
        .optimize = optimize,
    });
    const gui_module = builder.createModule(.{
        .root_source_file = builder.path("src/native/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "paint_z_api", .module = api_translate.createModule() }},
    });
    if (target.result.os.tag == .windows) {
        const win32_translate = builder.addTranslateC(.{
            .root_source_file = builder.path("src/native/win32.h"),
            .target = target,
            .optimize = optimize,
        });
        win32_translate.defineCMacro("WIN32_LEAN_AND_MEAN", "1");
        gui_module.addImport("win32", win32_translate.createModule());
    }
    const gui = builder.addExecutable(.{
        .name = "paint-z-gui",
        .root_module = gui_module,
    });
    gui.root_module.addIncludePath(builder.path("include"));
    gui.root_module.linkLibrary(library);
    switch (target.result.os.tag) {
        .windows => {
            gui.root_module.linkSystemLibrary("user32", .{});
            gui.root_module.linkSystemLibrary("gdi32", .{});
        },
        .linux => gui.root_module.addRPathSpecial("$ORIGIN/../lib"),
        else => @panic("The native UI supports Windows and Linux only"),
    }
    builder.installArtifact(gui);
    const gui_tests = builder.addRunArtifact(builder.addTest(.{ .root_module = gui_module }));
    test_step.dependOn(&gui_tests.step);
    const gui_run = builder.addRunArtifact(gui);
    gui_run.addPassthruArgs();
    builder.step("gui", "Run the native painting workspace").dependOn(&gui_run.step);
    const smoke = builder.addRunArtifact(gui);
    smoke.addArg("--smoke-test");
    builder.step("smoke", "Exercise the native UI and shared library without a display").dependOn(&smoke.step);
}
