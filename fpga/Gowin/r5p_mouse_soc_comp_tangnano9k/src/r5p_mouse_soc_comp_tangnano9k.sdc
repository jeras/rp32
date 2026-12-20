//Copyright (C)2014-2026 GOWIN Semiconductor Corporation.
//All rights reserved.
//File Title: Timing Constraints file
//Tool Version: V1.9.12.03 
//Created Time: 2026-09-23 15:06:33
create_clock -name XTAL_IN -period 10 -waveform {0 5} [get_ports {XTAL_IN}]
