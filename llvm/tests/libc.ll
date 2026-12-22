target triple = "dagger64-unknown-elf"
; Byte-loop memcpy/memmove/memset: libcall stubs for the skeleton,
; compiled by the DAGGER backend itself.
define ptr @memcpy(ptr %dst, ptr %src, i64 %n) {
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
; Placeholder libcall stubs so libcalls.ll links; real implementations
; are compiler-rt work. They return zero and are never called by tests.
define double @__adddf3(double %a, double %b) {
entry:
  ret double 0.0
}
define float @__mulsf3(float %a, float %b) {
entry:
  ret float 0.0
}
define i128 @__divti3(i128 %a, i128 %b) {
entry:
  ret i128 0
}
