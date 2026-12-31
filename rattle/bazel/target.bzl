# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

"""The target that a build compiles for, as in `--//bazel:target=wasm32`."""

TargetInfo = provider(doc = "The selected compilation target.", fields = ["name"])

TARGETS = ["x86_64-linux", "wasm32", "wasm32-wasi"]

def _target_impl(ctx):
    value = ctx.build_setting_value
    if value not in TARGETS:
        fail("%s must be one of: %s (got %r)" % (ctx.label, ", ".join(TARGETS), value))
    return TargetInfo(name = value)

target = rule(
    doc = "Compilation target. Defaults to x86_64-linux.",
    implementation = _target_impl,
    build_setting = config.string(flag = True),
)

TARGET_ATTRIBUTES = {
    "_target": attr.label(default = "//bazel:target"),
    "_wasm_step": attr.label(default = "//bazel:wasm_step.py", allow_single_file = True, executable = True, cfg = "exec"),
    "_wasm_tools": attr.label(default = "//bazel:wasm_tools"),
}

def target_name(ctx):
    return ctx.attr._target[TargetInfo].name

def is_wasm(ctx):
    return target_name(ctx) in ("wasm32", "wasm32-wasi")

def is_wasi(ctx):
    return target_name(ctx) == "wasm32-wasi"

def run_wasm_step(ctx, step, compiler_args, stage_inputs, collect_outputs, extra_inputs = [], transitive_inputs = [], overlays = {}, progress_message = None, verdict_mode = None):
    """Runs one isolated wasm32/wasm32-wasi compiler action via wasm_step.py."""
    wrapper = ctx.actions.args()
    wrapper.add("--compiler", ctx.executable._rattle)
    wrapper.add("--step", step)
    if verdict_mode != None:
        wrapper.add("--verdict-mode", verdict_mode)

    tools = [ctx.executable._rattle]
    validator = ctx.attr._wasm_tools[DefaultInfo].files_to_run.executable
    if validator != None:
        wrapper.add("--validator", validator)
        tools.append(validator)

    for name in sorted(stage_inputs.keys()):
        wrapper.add("--stage", "%s=%s" % (name, stage_inputs[name].path))
    for dest in sorted(overlays.keys()):
        wrapper.add("--overlay", "%s=%s" % (overlays[dest].path, dest))
    for name in sorted(collect_outputs.keys()):
        wrapper.add("--collect", "%s=%s" % (name, collect_outputs[name].path))

    all_inputs = depset(stage_inputs.values() + overlays.values() + list(extra_inputs), transitive = transitive_inputs)
    inputs_list = ctx.actions.args()
    inputs_list.add_all(all_inputs, expand_directories = True)
    inputs_list.use_param_file("--inputs-file=%s", use_always = True)
    inputs_list.set_param_file_format("multiline")

    ctx.actions.run(
        executable = ctx.executable._wasm_step,
        arguments = [wrapper, inputs_list, "--", compiler_args],
        inputs = all_inputs,
        tools = tools,
        outputs = collect_outputs.values(),
        use_default_shell_env = True,
        execution_requirements = {"cpu:1": ""},
        mnemonic = "RattleWasm" + step.title().replace("-", ""),
        progress_message = progress_message or ("Running wasm32 %s of %%{label}" % step),
    )
