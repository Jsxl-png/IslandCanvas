# Album rendering follow-up candidate (local, based on Beta22)

Base: `305b5c15d97bd1b36f27348fa9dda6e4a0b09367`.
Branch: `fix/expanded-album-backdrop-only`.
This is a new local candidate, not the already delivered Beta22 packages.
Version identities are unchanged; no new commit, push, CI build or installation is authorized by this document.

## User-visible scope

- Rename only the expanded-album `albumExpandedCircle` label from 圆形裁切 to 圆形专辑. Preserve the key, default and all other settings.
- Native expanded-left album artwork gets a true circle alpha mask when its own expanded-circle setting is enabled, even with replacement OFF or no material/frames. It remains subject to the existing fresh/global/module/exact-host/presentation authorization.
- Compact and detached albums share `albumSelectedID`, `ICADAsset`, `ICADFrames` and `albumCircle`; no detached selection/circle preference is added. Native and selected-material circle follow the same compact style switch; expanded uses its separate setting.
- All authorized selected-material replacements use private artwork pixels. Only exact accepted native cover leaves are suppressed when backdrop hiding is OFF; their native animations are not deleted. Unknown/incomplete leaf discovery restores the original instead of hiding a larger ancestor.
- Expanded backdrop ON places private artwork beside the exact native artwork root, then suppresses that root (including its backing and package-external children), not its accessory, owner, island or window. Compact/side backdrop keys remain independent.
- Suppression uses an owned empty alpha mask and model opacity zero; restore compares both owner and current applied values. Native-circle masks intersect an existing native mask in matching local coordinates, without modifying that native mask's geometry; native replacement mask pointers are not overwritten during restoration.
- Native layout preparation never clears our private artwork to its initial nil contents. Same-asset parameter updates keep its presentation under the original valid lease. Explicit disable, changed material/identity, invalid ACK/source or lease expiration still restore original pixels.
- Expanded scale/offset returning to defaults immediately restores the root geometry clip baseline. Deferred post-layout revalidation also runs without frames, maintaining native-circle mode isolation.

## Evidence boundary

Production helper C tests, translated-production-method C++ layer doubles, source/mutation contracts and iOS arm64/arm64e object compilation are offline evidence only. They do not run UIKit/CoreAnimation rendering or prove the reported device symptom's unique cause. The double translates property/message syntax, not Apple's implementation.

Final verification evidence is generated outside the repository in a fresh `final-validation-*` directory. Initial failed legacy wiring assertions and earlier intermediate object files remain separately in `../validation-current/`; they are not final results.

Device acceptance still required: transparent lamp/PNG expanded-backdrop ON/OFF, non-1 native alpha/transforms and existing mask intersection, native expanded circle without replacement, compact/side native and material circles toggling independently from expanded, slider/style updates without original-cover flash, shared material changes, owner/slot handoff, native image updates, explicit disable and expired lease with no leftover artwork/masks.
