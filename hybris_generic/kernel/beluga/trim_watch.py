#!/usr/bin/env python3
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
"""trim_watch.py <dir with root/ and vendor/>: drop the services, HDF hosts and
apps a 900 MB watch without modem or camera does not need."""
import glob, json, os, re, shutil, sys
T = sys.argv[1]
SVC = set('''telephony telecom sharing_service msdp selection_service camera_service nwebspawn hybridspawn drm_service
app_domain_verify_agent security_guard cloudfileservice print_service cupsd
sane_service midi_server media_monitor web_native_messaging_service video_processing_service cast_engine_service
distributedsched dhardware intell_voice_service fusion_ranging mechbody gamecontroller_server object_editor_service
hiprofiler_daemon hiprofiler_plugins hiprofilerd'''.split())
HOSTS = set('''riladapter_host camera_host face_auth_host fingerprint_auth_host intell_voice_host clearplay_host
daudio_host dcamera_host'''.split())
APPS = set('''com.ohos.camera com.ohos.photos com.ohos.medialibrary.MediaLibraryData
com.ohos.ringtonelibrary.RingtoneLibraryData com.ohos.callui com.ohos.mms com.ohos.contacts com.ohos.contactsdataability
com.ohos.telephonydataability com.ohos.callsetting com.ohos.callrecorder com.ohos.emergencycommunication
com.ohos.spooler com.ohos.arkwebcore com.ohos.systemui com.ohos.launcher com.ohos.settings.faceauth
com.ohos.dlpmanager com.ohos.UserFile.ExternalFileManager com.ohos.filemanager com.ohos.updateapp
com.example.distributedcalc com.ohos.distributedmusicplayer ohos.telephony.resources
com.ohos.note com.ohos.intelligentscene com.ohos.floatingnavigation com.ohos.dhardwareui com.ohos.certificatemanager'''.split())

def rewrite(path, obj):  # in place: keeps owner, mode and labels
    with open(path, 'w') as f:
        json.dump(obj, f, indent=4)

removed = set()
for f in glob.glob(T + '/root/system/etc/init/*.cfg'):
    try:
        j = json.load(open(f))
        names = [s['name'] for s in j.get('services', [])]
    except Exception:
        continue
    hit = SVC & set(names)
    if not hit:
        continue
    removed |= hit
    if len(hit) == len(names):
        os.remove(f)
    else:
        j['services'] = [s for s in j['services'] if s['name'] not in SVC]
        rewrite(f, j)
for f in glob.glob(T + '/root/system/profile/*'):
    m = re.search(r'"process"\s*:\s*"([^"]+)"', open(f, errors='ignore').read())
    if m and m.group(1) in SVC:
        os.remove(f)
f = T + '/vendor/etc/init/hdf_devhost.cfg'
j = json.load(open(f)); hosts = len(j['services'])
j['services'] = [s for s in j['services'] if s['name'] not in HOSTS]
rewrite(f, j)
f = T + '/root/system/etc/app/install_list.json'
a = json.load(open(f)); apps = len(a['install_list'])
a['install_list'] = [x for x in a['install_list'] if os.path.basename(x['app_dir']) not in APPS]
rewrite(f, a)
for x in glob.glob(T + '/root/system/app/*'):
    if os.path.basename(x) in APPS:
        shutil.rmtree(x)
print('trim: %d services, hosts %d -> %d, apps %d -> %d; not found: %s' % (
    len(removed), hosts, len(j['services']), apps, len(a['install_list']), ' '.join(sorted(SVC - removed)) or '-'))
