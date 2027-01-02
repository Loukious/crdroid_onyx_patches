# Mesa graphics drivers for onyx

Builds of Mesa for the Adreno 825 on Qualcomm's KGSL kernel driver. Version, source commits and SHA-256
hashes are in `manifest.json`, the licenses in `licenses/`.

| File | Driver |
|---|---|
| `hw/vulkan.adreno.so` | Turnip (Vulkan) |
| `egl/libgallium_dri.so` | freedreno (OpenGL ES) |
| `egl/libEGL_adreno.so`, `egl/libGLESv1_CM_adreno.so`, `egl/libGLESv2_adreno.so` | entry points of the OpenGL ES driver |

`scripts/vendor_xiaomi_onyx/0006-mesa-graphics-drivers.sh` installs them under Qualcomm's names, and
`ci/verify-images.sh` refuses a build that doesn't contain exactly these files.

- The ROM has no second driver to fall back to. If the drivers can't load, Android doesn't start.
- Protected buffers aren't supported, so protected video can be black where the GPU has to compose it.
- Qualcomm's OpenCL can't share images with OpenGL ES contexts anymore. It returns an error for that.

To update: replace the `.so.xz` files, then their `sha256`, `version` and `source` in `manifest.json`.
When the vendor blobs are updated, check that nothing else opens the libraries in `left_out`.
