# age test vectors

The official test vectors of the `age` format, from [C2SP/CCTV](https://github.com/C2SP/CCTV/tree/main/age) at commit `b88c4b206254ac543df240097e0f1fcc6a664821`, unchanged. Their licence allows copying them without attribution.

Left out: the armored ones, as the app only reads armor in key backups, where it forgives what pasting does to the text, and the `hybrid` ones, which use post-quantum keys that the app does not have.

`AgeVectorTests` runs them on a Mac.
