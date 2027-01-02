#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# From rattle/ after bootstrap. Use a new directory and keep the checker inputs.
set -euo pipefail
export LC_ALL=C
work=${1:-$(mktemp -d)}
if [[ $# -gt 0 ]]; then mkdir -- "$work"; fi
work=$(realpath "$work")
echo "Checking in $work"
src=tests/target-width/main.rt
# Read the same libraries, in order, as the bootstrap and Bazel. Use their hash function.
logic_inputs() {
    local folder library files=()
    logic=(--logic-hashes "$out/logic.hashes")
    sed -En '/name = "((compiler|stated)_)?logic"/,/^\)/ s|.*"//(.*)": "(.*)",|\1 \2|p' bazel/BUILD.bazel |
        sed 's|^antt:std |antt/lib |; s|^antt:native |antt/lib/native |; s|^antt:reals |antt/lib/reals |; s|^antt:text |antt/lib/native-text |; s|^antt:|antt/port/|; s|^logic/linux/table |build/call-table |' > "$out/libraries"
    if [[ $target == wasm32 ]]; then
        echo 'logic/wasm32/host RattleWasm32Host' >> "$out/libraries"
    else
        echo 'logic/linux/host RattleLinuxHost' >> "$out/libraries"
    fi
    while read -r folder library; do
        folder+=/src
        logic+=(--logic "$library=$folder")
        find -L "$folder" -name '*.antt' -printf '%P\n' | sort > "$out/files"
        mapfile -t files < "$out/files"
        bash bazel/hash_library.sh "$library" "$folder" "${files[@]}"
    done < "$out/libraries" > "$out/logic.hashes"
}

steps() {
    local step=$1 name=$2 dest=$3
    shift 3
    echo "checking $dest"
    build/rattle "$step" "${select[@]}" --crate-name "$name" --output "$dest" --library-crates core --threads 8 "$@"
}

# Bazel passes the handwritten specifications and proofs with their paths inside each module.
collect() {
    find -L "$1" -name '*.antt' -printf '%P=%p\n' | sort > "$out/files"
    while read -r it; do
        arguments+=(--antt "$it")
    done < "$out/files"
}

core() {
    local it src=library/core/src/lib.rt arguments=()
    local flags=(--max-type-depth 2 "${proof[@]}")
    steps interface core "$out/core.rti" --codegen-output "$out/core.rtc" "$src"
    collect library/core/specs
    for it in library/core/proofs/Impls.antt library/core/proofs/Impls/*.antt; do
        arguments+=(--antt "../proofs/${it#library/core/proofs/}=$it")
    done
    steps contracts core "$out/core.contracts" "${flags[@]}" "${arguments[@]}" "$src"
    arguments=()
    collect library/core/proofs
    for it in any-outline-unproved mem-unproved object-unproved slice-disjoint-unproved; do
        arguments+=(--unproved-module "$it")
    done
    steps theorem core "$out/core.theorem" "${flags[@]}" --sliced --contracts "$out/core.contracts" "${arguments[@]}" "$src"
}

run_native() {
    local code=0
    file "$1" | grep -F 'ELF 64-bit LSB' | grep -F x86-64
    "$1" </dev/null > "$1.stdout" 2> "$1.stderr" || code=$?
    echo "exit $code"
    test "$code" -eq 42
    test ! -s "$1.stdout"
    test ! -s "$1.stderr"
}
# Each refusal has one expected reason and no old output to hide a failed operation.
refuse() {
    local reason=$1 step=$2 name=$3 dest=$4 code=0
    shift 4
    test ! -e "$dest"
    steps "$step" "$name" "$dest" "$@" > "$dest.log" 2>&1 || code=$?
    if [[ $code != 1 || -e $dest ]] || ! grep -F -- "$reason" "$dest.log"; then
        cat "$dest.log" >&2
        echo "expected $reason, exit 1 and no $dest" >&2
        exit 1
    fi
}

# Check the same header before linking. Use core's codegen interface for const calls.
check_header() {
    local name=$1 reason=$2 source=$3
    printf '%s\n' "$source" > "$out/$name.rt"
    if [[ $target == wasm32 ]]; then
        refuse "$reason" interface sizes "$out/$name.rti" "${interfaces[@]}" "$out/$name.rt"
    else
        steps interface sizes "$out/$name.rti" "${interfaces[@]}" "$out/$name.rt"
        test -s "$out/$name.rti"
    fi
}

setup() {
    out=$work/$1
    target=$1
    select=(--target "$target")
    if [[ ! -e "$out/logic.args" ]]; then
        logic_inputs
        printf '%s\n' "${logic[@]}" > "$out/logic.args"
    else
        mapfile -t logic < "$out/logic.args"
    fi
    proof=("${logic[@]}" --checked-logic "$out/checked")
    interfaces=(--interface "$out/core.rti" --codegen-interface "$out/core.rtc")
    inputs=("${interfaces[@]}" --antt Lib.antt=tests/target-width/proofs/Lib.antt)
    client=("${inputs[@]}" --contracts "$out/core.contracts")
}

# A summary alone cannot identify what was proved. Inspect the sealed statement.
statement() {
    local part result=$1 cache=$1.cache
    if [[ $target == wasm32 ]]; then cache=$1.wasm32.cache; fi
    "${ANTT:-build/cargo/release/antt}" print "$cache/Program.oantt" > "$result.raw"
    grep -F 'sealed "Program.theorem"' "$result.raw" > "$result.statement"
    if [[ $target == wasm32 ]]; then
        grep -F 'sealed "Program.layouts_agree"' "$result.raw" | grep -F 'RattleLanguage.Wasm32.Agrees' > "$result.layouts"
    fi
    for part in RattleGuarantees.Verified.IsVerified Quoted-width.code Quoted-core.code "${@:2}"; do
        grep -Fq "$part" "$result.statement"
    done
}

# Change the guarantee, the word boundary, an atomic operation and a dependency in isolation.
sed 's/result ≡ 42 }$/result ≡ 43 }/' "$src" > "$work/wrong.rt"
sed 's/4294967295/4294967296/g' "$src" > "$work/wide.rt"
sed '/^    if boundary/i\    core::sync::atomic::fence(core::sync::atomic::Ordering::SeqCst);' "$src" > "$work/atomic.rt"
sed 's/wrapping_add(2)/checked_add(2).unwrap()/' "$src" > "$work/service.rt"
# Unsliced clients retain even uncalled functions.
{ cat "$src"; echo 'async fn later() -> u8 { 3 }'; } > "$work/coroutine.rt"
{ cat "$src"; echo 'pub fn callback() -> fn() -> u8 { || 1 }'; } > "$work/internal_indirect.rt"
{ cat "$src"; echo 'extern "C" fn foreign_target() -> u8 { 1 }
pub fn c_callback() -> extern "C" fn() -> u8 { foreign_target }'; } > "$work/indirect.rt"

for mode in x86_64-linux wasm32; do
    mkdir "$work/$mode"
    setup "$mode"
    if [[ $target == x86_64-linux ]]; then select=(); fi
    steps logic core "$out/checked" "${logic[@]}"
    core
    range='constant does not fit a 32-bit word on wasm32'
    check_header array "$range" 'pub fn size(x: [u8; 4294967296]) {}'
    check_header generic "$range" 'const fn num<const N: usize>() -> usize { N }
pub const VALUE: usize = num::<4294967296>();'
    check_header negative "$range" 'pub enum Flag { One = -2147483649 }'
    check_header successor "$range" 'pub enum Flag { One = 2147483647, Too }'
    check_header repr 'word-sized enum representation' '#[repr(usize)] pub enum Flag { One = 0 }'
    check_header overflow 'Overflow, in `sizes::add`' 'const fn add(x: usize) -> usize { x + 1 }
pub const VALUE: usize = add(4294967295usize);'
    check_header aggregate 'UnsupportedWasm32Constant, in `core::mem::size_of`' \
        'pub const VALUE: usize = core::mem::size_of::<(u8, u16)>();'
    check_header offset 'UnsupportedWasm32Constant' "static BYTES: [u8; 2] = [40, 42];
pub const OTHER: &'static u8 = &BYTES[1];"
    # Keep both endpoints and explicitly wide integers available on either target.
    cat > "$out/bounds.rt" <<'EOF'
pub enum Word { Low = -2147483648, High = 2147483647 }
#[repr(i64)] pub enum Wide { One = 2147483648 }
const fn num<const N: usize>() -> usize { N }
pub const VALUE: usize = num::<4294967295>();
pub const LARGE: u64 = 4294967296u64;
EOF
    steps interface sizes "$out/bounds.rti" "${interfaces[@]}" "$out/bounds.rt"
    test -s "$out/bounds.rti"
    # The final argument is the portable client's theorem or its replacement.
    printf '%s\n' "${proof[@]}" "$out/core.theorem" > "$out/args"
    if [[ $target == x86_64-linux ]]; then
        steps theorem width "$out/default.theorem" "${proof[@]}" "${client[@]}" "$src"
        steps verdict width "$out/default" "${proof[@]}" "$out/core.theorem" "$out/default.theorem"
        run_native "$out/default"
        statement "$out/default" RattleLanguage.Target.x86_64 RattleLinux.SystemCalls.linux_calls \
            RattleLinuxInputs.Inputs.linux_loader Rattle-width-contracts.main-guarantee
        select=(--target "$target")
        steps interface core "$out/explicit.rti" --codegen-output "$out/explicit.rtc" library/core/src/lib.rt
        cmp "$out/core.rti" "$out/explicit.rti"
        cmp "$out/core.rtc" "$out/explicit.rtc"
    fi
    steps theorem width "$out/width.theorem" "${proof[@]}" "${client[@]}" "$src"
    steps verdict width "$out/verdict" "${proof[@]}" "$out/core.theorem" "$out/width.theorem"
    if [[ $target == wasm32 ]]; then
        grep -F 'checked MIR: width::main on wasm32' "$out/verdict"
        grep -Fx 'axioms: none' "$out/verdict"
        steps theorem sizes "$out/sizes.theorem" "${proof[@]}" "${client[@]}" tests/target-width/constants.rt
        cat > "$out/excess.rt" <<'EOF'
const OVER: usize = 4294967295usize + 1;
pub fn exceeds() -> [u8; OVER] { [] }
EOF
        refuse 'constant does not fit a 32-bit word on wasm32' theorem sizes "$out/over" "${proof[@]}" "${client[@]}" "$out/excess.rt"
        statement "$out/verdict" RattleLanguage.Wasm32.wasm32 RattleStatements.Linking.Bare.bare_calls \
            RattleStatements.Linking.Launching.no_loader RattleDescriptions.Program.claim_of \
            Rattle-width-contracts.main-claim RattleOwnership.Model.nil
    else
        run_native "$out/verdict"
        statement "$out/verdict" RattleLanguage.Target.x86_64 RattleLinux.SystemCalls.linux_calls \
            RattleLinuxInputs.Inputs.linux_loader Rattle-width-contracts.main-guarantee
        cmp "$out/default.statement" "$out/verdict.statement"
        cmp "$out/default" "$out/verdict"
    fi

    refuse 'goal returns,' theorem width "$out/wrong" "${proof[@]}" "${client[@]}" "$work/wrong.rt"
    grep -F 'result ≡ 43' "$out/wrong.log"
    steps theorem width "$out/internal_indirect.theorem" "${proof[@]}" "${client[@]}" "$work/internal_indirect.rt"
    steps verdict width "$out/internal_indirect" "${proof[@]}" "$out/core.theorem" "$out/internal_indirect.theorem"
    if [[ $target == wasm32 ]]; then
        grep -F 'checked MIR: width::main on wasm32' "$out/internal_indirect"
        grep -Fx 'axioms: none' "$out/internal_indirect"
    else
        run_native "$out/internal_indirect"
    fi
    for challenge in wide atomic service coroutine indirect; do
        steps theorem width "$out/$challenge.theorem" "${proof[@]}" "${client[@]}" "$work/$challenge.rt"
        if [[ $target == wasm32 ]]; then
            case "$challenge" in
                wide) reason='a machine word requires 64 bits' ;;
                service) reason='unsupported intrinsic or host service' ;;
                atomic) reason='atomic operations are unsupported' ;;
                coroutine) reason='coroutine resumption' ;;
                indirect) reason='indirect dispatch' ;;
                *) exit 1 ;;
            esac
            refuse "$reason" verdict width "$out/$challenge" "${proof[@]}" "$out/core.theorem" "$out/$challenge.theorem"
            grep -q '^error: wasm32 cannot verify ' "$out/$challenge.log"
        else
            steps verdict width "$out/$challenge" "${proof[@]}" "$out/core.theorem" "$out/$challenge.theorem"
            run_native "$out/$challenge"
        fi
    done
done

# An unchecked native execution option or a conditional skip cannot stand in for a proof.
select=()
refuse 'unknown target' interface width "$work/unknown" --target wasm64 "$src"
refuse 'only once' interface width "$work/twice" --target wasm32 --target x86_64-linux "$src"
select=(--target wasm32)
refuse "wasm32 doesn't take" interface width "$work/processor" --processor x86-64-v3 "$src"
refuse 'closed proof' verdict width "$work/image" --image unused
refuse 'wasm32 supports only' bodies width "$work/bodies" "$src"
printf 'fn main() -> u8 { 0 }\n' > "$work/plain.rt"
refuse 'closed proof' theorem width "$work/tests" --tests "$work/plain.rt"
refuse 'closed proof' theorem width "$work/trial" --trial "$work/plain.rt"

# Only interface-visible types force this step to resolve the conditional item.
for profile in wasm32 x86_64-linux; do
    condition='#[cfg(all(target_arch="wasm32", target_os="unknown", target_family="wasm", target_pointer_width="32", target_endian="little", not(unix), not(target_has_atomic="ptr")))]'
    if [[ $profile == x86_64-linux ]]; then
        condition='#[cfg(all(target_arch="x86_64", target_os="linux", target_family="unix", target_pointer_width="64", target_endian="little", unix, target_has_atomic="ptr"))]'
    fi
    printf '%s\npub struct Word(u8);\npub fn read(w: Word) -> Word { w }\n' "$condition" > "$work/$profile.rs"
done

# A valid file with just the opposite selection must identify both targets.
for target in wasm32 x86_64-linux; do
    other=wasm32
    if [[ $target == wasm32 ]]; then other=x86_64-linux; fi
    setup "$target"
    foreign=$work/$other
    steps interface profile "$out/selected" "$work/$target.rs"
    test -s "$out/selected"
    refuse 'nothing named `Word` is in scope' interface profile "$out/excluded" "$work/$other.rs"
    reason="expected \`$target\`, found \`$other\`"
    printf '#![targets("%s")]\nfn main() -> u8 { 0 }\n' "$other" > "$out/restricted.rt"
    refuse "doesn't support \`$target\`" interface width "$out/restriction" --interface "$out/core.rti" "$out/restricted.rt"
    refuse "$reason" interface width "$out/interface" --untracked --interface "$foreign/core.rti" --codegen-interface "$out/core.rtc" "$src"
    refuse "$reason" interface width "$out/codegen" --untracked --interface "$out/core.rti" --codegen-interface "$foreign/core.rtc" "$src"
    refuse "$reason" verdict width "$out/logic" "${logic[@]}" --checked-logic "$foreign/checked" "$out/core.theorem" "$out/width.theorem"
    refuse "$reason" verdict width "$out/theorem" "${proof[@]}" "$out/core.theorem" "$foreign/width.theorem"
    refuse "$reason" theorem width "$out/contracts" "${proof[@]}" "${inputs[@]}" --contracts "$foreign/core.contracts" "$src"
    ln "$out/core.contracts" "$out/mixed"
    ln "$foreign/core.contracts.below" "$out/mixed.below"
    refuse "$reason" theorem width "$out/sidecar" "${proof[@]}" "${inputs[@]}" --contracts "$out/mixed" "$src"
done

# A malformed same-target sidecar must fail its pairing check before decoding.
setup x86_64-linux
cp "$out/core.contracts.below" "$out/damaged.below"
truncate -s -1 "$out/damaged.below"
ln "$out/core.contracts" "$out/damaged"
refuse "wasn't made with $out/damaged" theorem width "$out/short" "${proof[@]}" "${inputs[@]}" --contracts "$out/damaged" "$src"

echo "Target checks passed. Retained inputs in $work."
