#!/usr/bin/env python3
"""Exercise the v0.21 drive and inspection workflow on an isolated package copy."""
import argparse
import base64
import json
import math
from pathlib import Path
import shutil
import sys
from tempfile import TemporaryDirectory
import time

from maccad_mcp import Client

ROOT = Path(__file__).resolve().parents[1]
MODEL = ROOT / 'Examples' / '275 Nautilus Azimuth Thruster.maccad'


def check(client, source, folder, output):
    model = folder / source.name
    shutil.copytree(source, model)
    design = json.loads((model / 'manifest.json').read_text())
    ids = {b['name']: b['id'] for b in design['bodies']}
    client.initialize("Nautilus bench")
    catalog = client.request('tools/list')['result']['tools']
    print(len(catalog), 'MCP tools')
    for layout, teeth, options in [('bevel', 24, {'spiralDegrees':20}), ('worm',12,{'wormStarts':-2}), ('differential',20,{})]:
        pair = client.call('gear_drive',layout=layout,driverTeeth=teeth,wheelTeeth=32,
                           moduleMM=4,faceWidthMM=12,motorRPM=20,**options)
        assert pair['steps'] and (layout!='worm' or pair['wheelTurnsPerInput']==-1/16)
    loaded = client.call('open_document',path=str(model),compact=True)
    assert not loaded['rebuildIssues'] and loaded['activeBodyCount'] == len(design['bodies']), str(loaded)[:500]
    print(loaded['activeBodyCount'],'bodies,',loaded['featureCount'],'features')
    handle = loaded['id']
    opened = dict(document=handle,revision=loaded['revision'])

    def chart(tool, filename, **kwargs):
        response = client.call_with_content(tool, image=True, **kwargs)
        data = base64.b64decode(next(x['data'] for x in response['content'] if x['type']=='image'))
        assert data.startswith(b'\x89PNG')
        if output:
            (output / (filename+'.png')).write_bytes(data)
        return response['structuredContent']

    baseline = client.call('drive_engineering',action='analyze')['report']
    assert baseline['drive']['outputRPM']==125 and baseline['result']['remainingPreloadN']==0
    report = chart('drive_engineering','thrust',action='analyze',inputs=dict(preloadN=1000,leftSpeedFraction=0),
                   differential=True)['report']
    assert report['drive']['differential']['rightRPM']==250 and 262<report['result']['remainingPreloadN']<263
    search = client.call('drive_engineering',action='optimize',limits={'minRemainingPreloadN':100},objective='mass',
                         grid=dict(bearings=['6208','7208BW'],materials=['steel'],insideMM=[0,14],preloadN=[250,1000]))['search']
    assert (search['evaluated'],search['feasible'],search['frontier'])==(8,4,2)
    print('Drive',baseline['drive']['outputRPM'],'rpm,',baseline['drive']['outputNm'],'Nm. Retained preload',
          report['result']['remainingPreloadN'],'N.',search['frontier'],'Pareto candidates')
    hub = dict(**opened, body=ids['Hub race 3'])
    features = client.call('precision',**hub)
    rim = next(x['id'] for x in features['rims'] if abs(x['diameterMM']-70)<1e-4)
    probe = dict(**hub,rim=rim,toleranceMM=.10,offsetMM=[.036,.048])
    inspection = chart('precision','position',**probe)
    assert abs(inspection['deviationMM']-.12)<1e-6 and inspection['marginMM']<0
    mmc = client.call('precision',**probe,condition='hole',limitsMM=[70,70.2],measuredDiameterMM=70.04)
    assert mmc['marginMM']>0
    cut = chart('cutter_access','access',**opened,body=ids['Blade 1 · swept foil'],diameterMM=8,stickoutMM=40,
                holderMM=24,samples=240,maximumTiltDegrees=28)
    assert 0<cut['indexedCoverage']<cut['tiltedCoverage']<=1 and cut['setups']
    print('Position',inspection['status'],mmc['status'],'Blade coverage',cut['indexedCoverage'],cut['tiltedCoverage'])

    def pose(action,**options):
        return client.call('compound_motion',**opened,action=action,**options)

    original = pose('inspect')
    assert len(original['joints'])==len(design['compoundMotion']['joints'])
    assert pose('clear',preview=True)['configured']
    changed = original['joints']
    changed[0]['name']='Preview'
    assert pose('save',joints=changed,preview=True)['preview']
    assert pose('inspect')['joints'][0]['name']!='Preview'

    def render(name):
        if output:
            file = folder / (name+'.png')
            client.call('export_image',document=handle,subject='studio',resolution='hd',path=str(file))
            shutil.copy2(file,output)

    def recall(index):
        client.call('saved_view',document=handle,action='recall',viewID=design['savedCameraViews'][index]['id'])

    recall(0)
    render('0')
    moved = pose('show',angleDegrees=24,steeringDegrees=26,pitchDegrees=-45,detail=True)
    assert moved['movingBodies']==len(moved['transforms'])>100
    transforms = {item['body']:item['transform'] for item in moved['transforms']}
    assert ids['Turntable'] in transforms and ids['Annulus'] not in transforms
    pitch = pose('show',angleDegrees=0,steeringDegrees=0,pitchDegrees=-45,detail=True)
    rotations = {item['body']: item['transform'] for item in pitch['transforms']}
    for blade in range(1,6):
        actual = rotations[ids[f'Blade {blade} · swept foil']]['rotation']
        assert math.isclose(math.hypot(*actual), math.pi/4)
    assert math.isclose(rotations[ids['Pitch yoke']]['translation'][0], -.37*45)
    pose('show',angleDegrees=24,steeringDegrees=26,pitchDegrees=-45)
    render('steer')
    if output:
        assert (output/'steer.png').read_bytes() != (output/'0.png').read_bytes()
    pose('play',rpm=12)
    time.sleep(.25)
    stopped = pose('pause')
    assert not stopped['playing'] and stopped['angleDegrees']>24
    assert not pose('close')['active']
    print('Motion',moved['movingBodies'],'bodies. Paused at',stopped['angleDegrees'],'degrees')
    if output:
        for i in range(1,len(design['savedCameraViews'])):
            recall(i)
            render(str(i))
    saved = pose('save',joints=changed,preview=False)
    assert saved['revision'] > opened['revision']
    try:
        pose('clear')
    except RuntimeError as exc:
        assert 'revision' in str(exc)
    else:
        raise AssertionError('Cleared the rig using a stale revision')
    client.call('save_document',document=handle)
    client.call('close_document',document=handle)
    restored = client.call('open_document',path=str(model),compact=True)
    opened.update(document=restored['id'],revision=restored['revision'])
    assert pose('inspect')['joints']==changed
    assert not pose('clear')['configured']
    assert (source/'manifest.json').read_bytes() != (model/'manifest.json').read_bytes()
    assert json.loads((source/'manifest.json').read_text()) == design
    client.call('save_document',document=restored['id'])
    client.call('close_document',document=restored['id'])
    print('Joint edits, stale revision protection, save/reopen, clear and source integrity passed.')


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app',type=Path,default=ROOT/'.build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad')
    parser.add_argument('--model',type=Path,default=MODEL)
    parser.add_argument('--images',type=Path)
    args=parser.parse_args()
    if args.images:
        args.images.mkdir(parents=True,exist_ok=True)
    with TemporaryDirectory() as folder, Client(str(args.app),sys.stderr,timeout=180) as client:
        check(client,args.model,Path(folder),args.images)
