# Changes from V1
* Added support for Raven RBSP format which includes light styles.
    * With regards to light styles, also supports the q3map2 Q3 light styles hack and attempts to sync an OmniLight3D as well (if lights are kept on map compile).
* Updated entity shader to work with styled light grids.
* Shader converter exists now, supports Q3 and Raven style shaders with some limited DP support as well.
    * Converted shaders require their own clock, set in the global shaders and driven by the BSPScene node. They do not use the built-in TIME constant so they can be synced with game events better.
    * Converted shaders also use special noise and wave forms, tech3_noise.
* Runtime PK3 loader from the "user://" directory - purposefully limited so PK3s can be used for modding with your own games rather than a resource in and of themselves, tech3_pk3.
    * PK3 loading works like a virtual file system, later PK3s override earlier loads.
    * Main import process no longer uses specialized classes to cut down on memory usage as a result of this.
* Entity remapping now done via a Resource (Tech3Entities) instead of a ConfigMap, should work better for project exports.
* Added deluxemapping support and shaders for modelspace and tangentspace stored light directions.
    * Also provided a deluxemapping PBR-ish shader for use in your own materials.
    * This includes a DP-ish water shader as well with refractions and cheap screen texture reflections. Probably could use more work.
* Flare support fully implemented, should work with both IBSP and RBSP style flares.
* BSPScene given a fairly extensive public API for performing light style changes at runtime, and light grid lookups.
* Support sky rotation (Q2/FTE style) via worldspawn keys and BSPScene API.
