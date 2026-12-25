# Third-party code: this folder is not under the repo's MIT license

The SDRAM controller in this folder comes from Altera's Nios V example designs
for the Atum A3 Nano ([altera-fpga/agilex3-ed-niosv](https://github.com/altera-fpga/agilex3-ed-niosv),
`sources/custom_logic/core_sdram_axi/`), which packages Ultra-Embedded's
[core_sdram_axi4](https://github.com/ultraembedded/core_sdram_axi4).

| File | Author | License |
|---|---|---|
| `sdram_axi.v`, `sdram_axi_core.v`, `sdram_axi_pmem.v`, `README.md` | Ultra-Embedded.com | GPL, version 2 or later (see each file's header; `LICENSE.txt` is the GPL version 3 text that came with them) |
| `core_sdram_axi4_hw.tcl` | Altera Corporation | Altera's example license, in `ALTERA-LICENSE.txt` |

One change from Altera's copy: `core_sdram_axi4_hw.tcl` gains three lines

```tcl
set_interface_assignment axi4_slave embeddedsw.configuration.isMemoryDevice 1
set_interface_assignment axi4_slave embeddedsw.configuration.isNonVolatileStorage 0
set_interface_assignment axi4_slave embeddedsw.configuration.isPrintableDevice 0
```

so that `niosv-bsp` accepts the SDRAM as a memory. Without it the BSP generator
stops with "Memory device sdram not found".
