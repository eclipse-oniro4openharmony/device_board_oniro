#!/system/bin/sh
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
#
# Loads the audio and WiFi modules in dependency order. They need the DSP and
# the WCNSS firmware, which the Android guest's init starts.
D=/vendor/modules
log() { echo "load_modules: $*" > /dev/kmsg; }
n=0
# param prints a trailing space after the value
while [ $n -lt 90 ]; do case "$(param get android.composer.ready)" in 1*) break;; esac; sleep 1; n=$((n+1)); done
for m in audio_q6_notifier audio_apr audio_wglink audio_adsp_loader audio_q6 audio_usf audio_pinctrl_wcd \
         audio_swr audio_wcd_core audio_swr_ctrl audio_platform audio_hdmi audio_stub audio_digital_cdc \
         audio_wcd9xxx audio_mbhc audio_wcd_cpe audio_machine_msm8909 audio_machine_msm8909_bg audio_tfa98xx wlan; do
    insmod $D/$m.ko 2>/dev/null && log "$m" || log "$m failed"
done
