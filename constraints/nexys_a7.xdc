# =============================================================================
# nexys_a7.xdc  --  VGA_GAME pin/timing constraints for Digilent Nexys A7-100T
# FPGA: XC7A100T-1CSG324C      Tool: Vivado 2019.1 / 2020.2
# Pin locations follow Digilent's Nexys-A7-100T-Master.xdc.
# =============================================================================

# -----------------------------------------------------------------------------
# 100 MHz board clock
# -----------------------------------------------------------------------------
set_property -dict { PACKAGE_PIN E3    IOSTANDARD LVCMOS33 } [get_ports { clk }]
create_clock -add -name sys_clk_pin -period 10.000 -waveform {0 5} [get_ports { clk }]

# Nexys A7 configuration bank 0 is powered at 3.3 V.
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]

# -----------------------------------------------------------------------------
# CPU_RESETN pushbutton (C12), active-low. Two-FF reset synchronizer is in RTL.
# -----------------------------------------------------------------------------
set_property -dict { PACKAGE_PIN C12   IOSTANDARD LVCMOS33 } [get_ports { rst_n }]

# -----------------------------------------------------------------------------
# Nexys A7 user pushbuttons BTN* are ACTIVE-HIGH (pressed = HIGH).
# The legacy key_*_n port names are kept; game_top inverts them before the
# active-low key_debounce inputs, so level/press pulses are active-high.
#   KEY0 = BTNL : move left
#   KEY1 = BTNR : move right
#   KEY2 = BTND : fire
#   KEY3 = BTNU : start / restart
#   BTNC          : pause / resume
# -----------------------------------------------------------------------------
set_property -dict { PACKAGE_PIN P17   IOSTANDARD LVCMOS33 } [get_ports { key_left_n  }] ; # BTNL / KEY0
set_property -dict { PACKAGE_PIN M17   IOSTANDARD LVCMOS33 } [get_ports { key_right_n }] ; # BTNR / KEY1
set_property -dict { PACKAGE_PIN P18   IOSTANDARD LVCMOS33 } [get_ports { key_fire_n  }] ; # BTND / KEY2
set_property -dict { PACKAGE_PIN M18   IOSTANDARD LVCMOS33 } [get_ports { key_start_n }] ; # BTNU / KEY3
set_property -dict { PACKAGE_PIN N17   IOSTANDARD LVCMOS33 } [get_ports { key_pause_n }] ; # BTNC

# -----------------------------------------------------------------------------
# USB HID host bridge (J5 "USB HOST") -> PS/2 scan-code interface.
# Plug a USB keyboard into J5. The on-board USB HID host converts the keyboard
# reports into PS/2 Scan Code Set 2 on these two FPGA pins.
# -----------------------------------------------------------------------------
set_property -dict { PACKAGE_PIN F4    IOSTANDARD LVCMOS33 } [get_ports { ps2_clk }]
set_property -dict { PACKAGE_PIN B2    IOSTANDARD LVCMOS33 } [get_ports { ps2_data }]

# -----------------------------------------------------------------------------
# VGA connector -- 12-bit resistor-ladder DAC, RGB444
# -----------------------------------------------------------------------------
set_property -dict { PACKAGE_PIN A3    IOSTANDARD LVCMOS33 } [get_ports { vga_r[0] }]
set_property -dict { PACKAGE_PIN B4    IOSTANDARD LVCMOS33 } [get_ports { vga_r[1] }]
set_property -dict { PACKAGE_PIN C5    IOSTANDARD LVCMOS33 } [get_ports { vga_r[2] }]
set_property -dict { PACKAGE_PIN A4    IOSTANDARD LVCMOS33 } [get_ports { vga_r[3] }]
set_property -dict { PACKAGE_PIN C6    IOSTANDARD LVCMOS33 } [get_ports { vga_g[0] }]
set_property -dict { PACKAGE_PIN A5    IOSTANDARD LVCMOS33 } [get_ports { vga_g[1] }]
set_property -dict { PACKAGE_PIN B6    IOSTANDARD LVCMOS33 } [get_ports { vga_g[2] }]
set_property -dict { PACKAGE_PIN A6    IOSTANDARD LVCMOS33 } [get_ports { vga_g[3] }]
set_property -dict { PACKAGE_PIN B7    IOSTANDARD LVCMOS33 } [get_ports { vga_b[0] }]
set_property -dict { PACKAGE_PIN C7    IOSTANDARD LVCMOS33 } [get_ports { vga_b[1] }]
set_property -dict { PACKAGE_PIN D7    IOSTANDARD LVCMOS33 } [get_ports { vga_b[2] }]
set_property -dict { PACKAGE_PIN D8    IOSTANDARD LVCMOS33 } [get_ports { vga_b[3] }]
set_property -dict { PACKAGE_PIN B11   IOSTANDARD LVCMOS33 } [get_ports { vga_hs   }] ; # VGA_HS, positive
set_property -dict { PACKAGE_PIN B12   IOSTANDARD LVCMOS33 } [get_ports { vga_vs   }] ; # VGA_VS, positive

# -----------------------------------------------------------------------------
# User LEDs -- active-high
#   LED[7:0]  binary score, LED[12] sticky render overrun fault,
#   LED[13] START, LED[14] PLAYING, LED[15] GAME_OVER
# -----------------------------------------------------------------------------
set_property -dict { PACKAGE_PIN H17   IOSTANDARD LVCMOS33 } [get_ports { led[0]  }]
set_property -dict { PACKAGE_PIN K15   IOSTANDARD LVCMOS33 } [get_ports { led[1]  }]
set_property -dict { PACKAGE_PIN J13   IOSTANDARD LVCMOS33 } [get_ports { led[2]  }]
set_property -dict { PACKAGE_PIN N14   IOSTANDARD LVCMOS33 } [get_ports { led[3]  }]
set_property -dict { PACKAGE_PIN R18   IOSTANDARD LVCMOS33 } [get_ports { led[4]  }]
set_property -dict { PACKAGE_PIN V17   IOSTANDARD LVCMOS33 } [get_ports { led[5]  }]
set_property -dict { PACKAGE_PIN U17   IOSTANDARD LVCMOS33 } [get_ports { led[6]  }]
set_property -dict { PACKAGE_PIN U16   IOSTANDARD LVCMOS33 } [get_ports { led[7]  }]
set_property -dict { PACKAGE_PIN V16   IOSTANDARD LVCMOS33 } [get_ports { led[8]  }]
set_property -dict { PACKAGE_PIN T15   IOSTANDARD LVCMOS33 } [get_ports { led[9]  }]
set_property -dict { PACKAGE_PIN U14   IOSTANDARD LVCMOS33 } [get_ports { led[10] }]
set_property -dict { PACKAGE_PIN T16   IOSTANDARD LVCMOS33 } [get_ports { led[11] }]
set_property -dict { PACKAGE_PIN V15   IOSTANDARD LVCMOS33 } [get_ports { led[12] }]
set_property -dict { PACKAGE_PIN V14   IOSTANDARD LVCMOS33 } [get_ports { led[13] }]
set_property -dict { PACKAGE_PIN V12   IOSTANDARD LVCMOS33 } [get_ports { led[14] }]
set_property -dict { PACKAGE_PIN V11   IOSTANDARD LVCMOS33 } [get_ports { led[15] }]

# -----------------------------------------------------------------------------
# Onboard mono PWM audio (Nexys A7 3.5 mm jack). AUD_SD high enables the
# headphone/speaker amplifier; AUD_PWM is the 100 MHz sigma-delta bitstream.
# Connect the jack to an amplified speaker / powered desktop speaker.
# -----------------------------------------------------------------------------
set_property -dict { PACKAGE_PIN A11   IOSTANDARD LVCMOS33 } [get_ports { aud_pwm }] ; # AUD_PWM
set_property -dict { PACKAGE_PIN D12   IOSTANDARD LVCMOS33 } [get_ports { aud_sd  }] ; # AUD_SD

# -----------------------------------------------------------------------------
# microSD card in SPI mode (J1). SD_RESET must be driven LOW to power the slot.
# The 4-bit host interface is repurposed: DAT3 = SPI CS, CMD = MOSI, DAT0 = MISO.
# -----------------------------------------------------------------------------
set_property -dict { PACKAGE_PIN E2    IOSTANDARD LVCMOS33 } [get_ports { sd_reset }]
set_property -dict { PACKAGE_PIN B1    IOSTANDARD LVCMOS33 } [get_ports { sd_sck   }]
set_property -dict { PACKAGE_PIN C1    IOSTANDARD LVCMOS33 } [get_ports { sd_cmd   }]
set_property -dict { PACKAGE_PIN C2    IOSTANDARD LVCMOS33 } [get_ports { sd_dat0  }]
set_property -dict { PACKAGE_PIN E1    IOSTANDARD LVCMOS33 } [get_ports { sd_dat1  }]
set_property -dict { PACKAGE_PIN F1    IOSTANDARD LVCMOS33 } [get_ports { sd_dat2  }]
set_property -dict { PACKAGE_PIN D2    IOSTANDARD LVCMOS33 } [get_ports { sd_dat3  }]

# -----------------------------------------------------------------------------
# Optional UART pins are intentionally not connected by this design.  If you
# add a serial score/telemetry output later, the Nexys A7 pins are:
#   UART_TXD_IN  C4  (FPGA input  <- USB-UART TX)
#   UART_RXD_OUT D4  (FPGA output -> USB-UART RX)
# -----------------------------------------------------------------------------
# set_property -dict { PACKAGE_PIN C4 IOSTANDARD LVCMOS33 } [get_ports { uart_rxd }]
# set_property -dict { PACKAGE_PIN D4 IOSTANDARD LVCMOS33 } [get_ports { uart_txd }]

# -----------------------------------------------------------------------------
# Asynchronous human-interface inputs are synchronized/debounced in RTL; they
# are not synchronous data inputs and therefore get no input delay.
# VGA outputs drive a resistor-ladder DAC rather than a synchronous receiver;
# they are intentionally left without an output delay (their timing is visible
# in the 50 MHz pixel timing tested by simulation).
# -----------------------------------------------------------------------------
set_false_path -from [get_ports { rst_n key_left_n key_right_n key_fire_n key_start_n key_pause_n ps2_clk ps2_data sd_dat0 }]
