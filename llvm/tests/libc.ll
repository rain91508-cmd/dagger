target triple = "dagger64-unknown-elf"
; Byte-loop memcpy/memmove/memset for the IR codegen tests,
; compiled by the DAGGER backend itself. (The C runtime versions
; live in llvm/runtime/string.c.)
define ptr @memcpy(ptr noalias %dst, ptr noalias %src, i64 %n) {
entry:
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%inext, %body]
  %done = icmp eq i64 %i, %n
  br i1 %done, label %out, label %body
body:
  %sp = getelementptr i8, ptr %src, i64 %i
  %v = load i8, ptr %sp
  %dp = getelementptr i8, ptr %dst, i64 %i
  store i8 %v, ptr %dp
  %inext = add i64 %i, 1
  br label %loop
out:
  ret ptr %dst
}
define ptr @memmove(ptr %dst, ptr %src, i64 %n) {
entry:
  %fwd = icmp ult ptr %dst, %src
  br i1 %fwd, label %fwd_loop, label %bwd_init
fwd_loop:
  %i = phi i64 [0, %entry], [%inext, %fwd_body]
  %done = icmp eq i64 %i, %n
  br i1 %done, label %out, label %fwd_body
fwd_body:
  %sp = getelementptr i8, ptr %src, i64 %i
  %v = load i8, ptr %sp
  %dp = getelementptr i8, ptr %dst, i64 %i
  store i8 %v, ptr %dp
  %inext = add i64 %i, 1
  br label %fwd_loop
bwd_init:
  br label %bwd_loop
bwd_loop:
  %j = phi i64 [%n, %bwd_init], [%jnext, %bwd_body]
  %bdone = icmp eq i64 %j, 0
  br i1 %bdone, label %out, label %bwd_body
bwd_body:
  %jnext = sub i64 %j, 1
  %bsp = getelementptr i8, ptr %src, i64 %jnext
  %bv = load i8, ptr %bsp
  %bdp = getelementptr i8, ptr %dst, i64 %jnext
  store i8 %bv, ptr %bdp
  br label %bwd_loop
out:
  ret ptr %dst
}
define ptr @memset(ptr %dst, i32 %c, i64 %n) {
entry:
  %cb = trunc i32 %c to i8
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%inext, %body]
  %done = icmp eq i64 %i, %n
  br i1 %done, label %out, label %body
body:
  %dp = getelementptr i8, ptr %dst, i64 %i
  store i8 %cb, ptr %dp
  %inext = add i64 %i, 1
  br label %loop
out:
  ret ptr %dst
}

; i128 division libcalls: honest shift-and-subtract over i128 ops the
; backend narrows to s64 pairs. (C runtime version: llvm/runtime/divti3.c.)
define i128 @__udivti3(i128 %a, i128 %b) {
entry:
  %zero = icmp eq i128 %b, 0
  br i1 %zero, label %out0, label %loop
out0:
  ret i128 0
loop:
  %i = phi i64 [127, %entry], [%inext, %body]
  %q = phi i128 [0, %entry], [%qnext, %body]
  %r = phi i128 [0, %entry], [%rnext, %body]
  %sh = shl i128 %r, 1
  %i128 = zext i64 %i to i128
  %abit = lshr i128 %a, %i128
  %bit = and i128 %abit, 1
  %r1 = or i128 %sh, %bit
  %ge = icmp uge i128 %r1, %b
  %rsub = sub i128 %r1, %b
  %rnext = select i1 %ge, i128 %rsub, i128 %r1
  %qbit = shl i128 1, %i128
  %qor = or i128 %q, %qbit
  %qnext = select i1 %ge, i128 %qor, i128 %q
  br label %body
body:
  %inext = sub i64 %i, 1
  %done = icmp slt i64 %inext, 0
  br i1 %done, label %out, label %loop
out:
  ret i128 %qnext
}
define i128 @__divti3(i128 %a, i128 %b) {
entry:
  %aneg = icmp slt i128 %a, 0
  %bneg = icmp slt i128 %b, 0
  %neg = xor i1 %aneg, %bneg
  %an = sub i128 0, %a
  %ua = select i1 %aneg, i128 %an, i128 %a
  %bn = sub i128 0, %b
  %ub = select i1 %bneg, i128 %bn, i128 %b
  %q = call i128 @__udivti3(i128 %ua, i128 %ub)
  %qn = sub i128 0, %q
  %res = select i1 %neg, i128 %qn, i128 %q
  ret i128 %res
}
