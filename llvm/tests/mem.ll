target triple = "dagger64-unknown-elf"
; Loads/stores all sizes, sign/zero extension, globals, alloca,
; unknown-mode aliasing (store then load same address), memcpy/memset/
; memmove via libcall stubs in libc.ll.
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare void @llvm.memmove.p0.p0.i64(ptr, ptr, i64, i1)
@data = global [4 x i64] [i64 10, i64 20, i64 30, i64 40]
@counter = global i64 0
define i64 @main() {
entry:
  %buf = alloca [16 x i8]
  %dst = alloca [4 x i64]
  store i8 -5, ptr %buf
  %b = load i8, ptr %buf
  %bok = icmp eq i8 %b, -5
  br i1 %bok, label %c2, label %fail1
fail1:
  ret i64 1
c2:
  %p2 = getelementptr [16 x i8], ptr %buf, i64 0, i64 2
  store i16 -1234, ptr %p2
  %h = load i16, ptr %p2
  %hok = icmp eq i16 %h, -1234
  br i1 %hok, label %c3, label %fail2
fail2:
  ret i64 2
c3:
  %p4 = getelementptr [16 x i8], ptr %buf, i64 0, i64 4
  store i32 305419896, ptr %p4
  %w = load i32, ptr %p4
  %wok = icmp eq i32 %w, 305419896
  br i1 %wok, label %c4, label %fail3
fail3:
  ret i64 3
c4:
  %p8 = getelementptr [16 x i8], ptr %buf, i64 0, i64 8
  store i64 -42, ptr %p8
  %d = load i64, ptr %p8
  %dok = icmp eq i64 %d, -42
  br i1 %dok, label %c5, label %fail4
fail4:
  ret i64 4
c5:
  ; unaligned access
  %p1 = getelementptr [16 x i8], ptr %buf, i64 0, i64 1
  store i32 287454020, ptr %p1
  %u = load i32, ptr %p1
  %uok = icmp eq i32 %u, 287454020
  br i1 %uok, label %c6, label %fail5
fail5:
  ret i64 5
c6:
  %gptr = getelementptr [4 x i64], ptr @data, i64 0, i64 2
  %g = load i64, ptr %gptr
  %gok = icmp eq i64 %g, 30
  br i1 %gok, label %c7, label %fail6
fail6:
  ret i64 6
c7:
  store i64 41, ptr @counter
  %cv = load i64, ptr @counter
  %cv1 = add i64 %cv, 1
  store i64 %cv1, ptr @counter
  %cv2 = load i64, ptr @counter
  %cvok = icmp eq i64 %cv2, 42
  br i1 %cvok, label %c8, label %fail7
fail7:
  ret i64 7
c8:
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr @data, i64 32, i1 false)
  %dptr = getelementptr [4 x i64], ptr %dst, i64 0, i64 3
  %dv = load i64, ptr %dptr
  %dvok = icmp eq i64 %dv, 40
  br i1 %dvok, label %c9, label %fail8
fail8:
  ret i64 8
c9:
  call void @llvm.memset.p0.i64(ptr %dst, i8 0, i64 32, i1 false)
  %zv = load i64, ptr %dst
  %zvok = icmp eq i64 %zv, 0
  br i1 %zvok, label %c10, label %fail9
fail9:
  ret i64 9
c10:
  call void @llvm.memmove.p0.p0.i64(ptr %dst, ptr @data, i64 32, i1 false)
  %mptr = getelementptr [4 x i64], ptr %dst, i64 0, i64 1
  %mv = load i64, ptr %mptr
  %mvok = icmp eq i64 %mv, 20
  br i1 %mvok, label %pass, label %fail10
fail10:
  ret i64 10
pass:
  ret i64 0
}
