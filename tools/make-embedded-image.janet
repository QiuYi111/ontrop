
(import ../src/main-embedded :as emb)

# Export the embedded image.
#
# Separate from `tools/make-image.janet` on purpose: that one starts from
# `src/main.janet`, which imports every REPL and frontend module, so its output
# is the desktop image whatever `--profile` says. This entry point starts from
# `src/main-embedded.janet`, which never imports them.

(def img (make-image emb/make-embedded-runtime))
(def out-path "build/ontrop_embedded_image.h")

(def buf (buffer/new (* (length img) 5)))
(buffer/push-string buf "#ifndef ONTROP_EMBEDDED_IMAGE_H\n#define ONTROP_EMBEDDED_IMAGE_H\n#include <stddef.h>\nstatic const unsigned char ontrop_embedded_image[] = {\n")

(var col 0)
(each b img
  (buffer/push-string buf (string/format "%d," b))
  (++ col)
  (when (= col 24)
    (buffer/push-byte buf 0x0a)
    (set col 0)))

(buffer/push-string buf "\n};\nstatic const size_t ontrop_embedded_image_len = sizeof(ontrop_embedded_image);\n#endif\n")
(spit out-path (string buf))
(printf "wrote %s (%d bytes image)" out-path (length img))
