# tools/make-image.janet -- compile src/main.janet into build/ontrop_image.h
(import ../src/main :as app)

(def img (make-image app/main))
(def out-path "build/ontrop_image.h")

(def buf (buffer/new (* (length img) 5)))
(buffer/push-string buf "#ifndef ONTROP_IMAGE_H\n#define ONTROP_IMAGE_H\n#include <stddef.h>\nstatic const unsigned char ontrop_image[] = {\n")

(var col 0)
(each b img
  (buffer/push-string buf (string/format "%d," b))
  (++ col)
  (when (= col 24)
    (buffer/push-byte buf 0x0a)
    (set col 0)))

(buffer/push-string buf "\n};\nstatic const size_t ontrop_image_len = sizeof(ontrop_image);\n#endif\n")
(spit out-path (string buf))
(printf "wrote %s (%d bytes image)" out-path (length img))
