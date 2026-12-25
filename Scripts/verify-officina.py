#!/usr/bin/env python3
"""MOD-144–146. Compare alternatives, exercise a project brief and run all four shop joints."""
from pathlib import Path
import argparse
import uuid
from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, decode_png, expect_error, near, temp_client
from printable_plates import check_plate
from officina import NAMES


def exercise(doc, n, out):
    assert not doc.opened['rebuildIssues'], doc.opened['rebuildIssues'][:1]
    before = doc.manifest()
    joints = {j['name']:j for j in before['assemblyJoints']}
    print(n, doc.opened['activeBodyCount'], 'active bodies', list(joints))
    assert len(joints) == (1 if n == 367 else 4)
    for name, j in joints.items():
        slider = j['kind'] == 'slider'
        setup = dict(motionID=j['id'], velocity=80 if slider else 12,
                     gravity=0, damping=0, continuous=not slider)
        test = doc.edit('test_design', **setup, seconds=1, samples=11, minimumTravel=75 if slider else 11)
        assert test['status']=='passed' and len(test['trace'])==11, (test['checks'],test['sample'])
        if name=='Lathe spindle':
            gains=[e['gain'] for e in test['rotors']]
            assert len(gains)==4, gains
            for a,b in zip(gains,[1,1,-4/3,16/9]):
                near(a,b)
        if name in ['Mill spindle','Drill spindle']:
            assert len(test['rotors'])==2
        print(name, test['checks'],test['peakEnergyJ'])
        opened=doc.edit('physics_playground',action='open', **setup)
        def control(action, **kw):
            return doc.edit('physics_playground',action=action,sessionID=opened['sessionID'],**kw)
        try:
            assert control('show', start=64 if slider else .7)['active']
            assert control('play',velocity=setup['velocity'])['playing']
            assert not control('pause')['playing']
        finally:
            assert not control('close')['active']
    if n==368:
        state=doc.edit('compound_motion',action='show',angleDegrees=150,steeringDegrees=12,pitchDegrees=5,detail=True)
        assert state['movingBodies']>=75
        doc.edit('compound_motion',action='close')
    context = doc.call("design_brief",workshop=True)
    result=doc.edit("check_buildability")
    assert context['workshop']==result['workshop']
    shop=result["buildability"]
    print("Shop",shop['state'],shop.get('costUSD'),shop.get('massGrams'),shop.get('printHours'))
    if n==367:
        assert shop['state']=='pass',shop['checks']
        near(shop['costUSD'],3.72)
        brief=result['workshop']
        profile=brief.pop("profile")
        profile.update(name="Test "+str(uuid.uuid4()),printerMM=[80,80,80])
        next(h for h in profile['hardware'] if h['code']=='M6-W')['quantity']=1
        doc.call("workshop",action="save",profile=profile)
        try:
            brief['budgetUSD']=3
            report=doc.edit('check_buildability',brief=brief,profileName=profile['name'])['buildability']
            assert {c["title"] for c in report["checks"] if c["state"]=="fail"}=={"Printer","Hardware","Parts budget"}
        finally:
            doc.call("workshop",action="delete",name=profile["name"])
        comparison=doc.call_with_content("explore_variants",revision=doc.revision,parameter="port_diameter",values=[10,12,14,15,16])
        pic=decode_png(comparison,strict=True)
        if out:
            (out/'Variants.png').write_bytes(pic)
        data=comparison['structuredContent']
        rows=data['alternatives']
        print([(r['name'],r.get('workshop'),r.get('error')) for r in rows])
        assert data['panelCount']==6 and all(r['eligible'] for r in rows)
        assert all(a['workshop']['massGrams']>b['workshop']['massGrams'] for a,b in zip(rows,rows[1:]))
        expect_error(lambda:doc.edit('explore_variants',parameter='port_diameter',values=[10,10]))
        plan=doc.preview('explore_variants',reviewID=data['reviewID'],name='Glacier')
        assert doc.edit('check_buildability',planId=plan['planId'])['buildability']['massGrams']>shop['massGrams']
        doc.cancel(plan)
        for name,label,orientation in [('Plinth','Base','inverted'),('Perforated wheel','Rotor','upright')]:
            body=next(b['id'] for b in before['bodies'] if b['name']==name)
            plan=doc.edit('print_studio',action='plan',profile=dict(width=180,depth=180,height=180,margin=5,gap=3),
                          orientation=orientation,assembled=False,bodies=[body])
            assert not plan['blocked'] and plan['report']['plateCount']==1
            path=(out or doc.path.parent)/(label+'.3mf')
            doc.edit('print_studio',action='write',reviewID=plan['reviewID'],plate=1,
                     path=str(path),acknowledgeWarnings=plan['needsAcknowledgment'])
            print(label, check_plate(path,{name:body},False),'triangles',len(plan['report']['findings']),'findings')
    assert doc.manifest()==before
    if out:
        for view in before['savedCameraViews']:
            doc.call("saved_view",action="recall",viewID=view["id"])
            doc.call("export_image",subject="studio",resolution="hd",path=str(out/(str(n)+'-'+view['name']+'.png')))
    if n==367:
        # Reject excess mass across variants, even after saving and reopening.
        brief=before['workshop'].copy()
        brief['maxMassGrams']=140
        applied=doc.edit('set_design_brief', action='replace',brief=brief)
        assert applied['buildability']['state']=='pass'
        doc.reopen(compact=True)
        assert doc.manifest()['workshop']['maxMassGrams']==140
        rotor=next(r['id'] for r in before['bodies'] if r['name']=='Perforated wheel')
        load = dict(body=rotor, fixedAxis=0, forceN=[0,0,-10], alloy="aluminum")
        sweep = dict(parameter="port_diameter", values=[10,12,14,15,16], includeImage=False)
        coarse = doc.edit("explore_variants", **sweep, loadCase=load)
        unresolved = [x for x in coarse['alternatives'] if 'unavailable' in x['strength']]
        assert unresolved and all(not x['eligible'] and 'Strength' in x['failed']
                                  and x['workshop']['costUSD'] > 0 and x['metrics']['volumeMM3'] > 0
                                  for x in unresolved)
        fine = doc.edit("explore_variants", **sweep, loadCase=dict(load, divisions=24))
        rows = fine['alternatives']
        solved = [x for x in rows if 'maxStressMPa' in x['strength']]
        assert len(solved) >= 4
        assert all(x['strength']['maxStressMPa'] > 0 and x['strength']['divisions'] == 24 for x in solved)
        assert all(not x['eligible'] for x in rows if 'unavailable' in x['strength'])
        print("Stress estimates at 14 and 24 divisions:", 5-len(unresolved), len(solved), "of five.")
        # Isolate the mass requirement from the optional structural screen.
        variants = doc.edit("explore_variants", **sweep)
        assert [x["eligible"] for x in variants['alternatives']] == [False, False, True, True, True]
        expect_error(lambda:doc.edit("explore_variants",reviewID=variants['reviewID'],name="Midnight"))
        assert not doc.edit('set_design_brief',action='clear')["hasBrief"]
        doc.undo()
        assert doc.manifest()["workshop"]["maxMassGrams"]==140
        doc.save()
        print("Mass gate refused both heavy wheels. Undo restored the brief.")


def verify(args):
    if args.out:
        args.out=args.out.resolve()
        args.out.mkdir(parents=True)
    with temp_client(args.app,"--mcp-mode","headless",name="Verify Officina",isolate_home=True,timeout=420) as (client,tmp):
        for n in args.models:
            source=EXAMPLES/f"{n} {NAMES[n]}.maccad"
            raw=(source/'manifest.json').read_bytes()
            if args.gallery:
                item=client.call_with_content('examples',action='read',example=n,image=True)
                assert decode_png(item,strict=True)
                print("Gallery",n,"verified")
            with DocSession.open_copy(client,source,tmp,compact=True) as doc:
                exercise(doc,n,args.out)
            assert raw==(source/'manifest.json').read_bytes()


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--app",type=Path,default=DEFAULT_APP)
    cli.add_argument("--models",type=int,choices=NAMES,nargs="+",default=[367,368])
    cli.add_argument("--out",type=Path,help="New directory for Studio images, comparison and plates")
    cli.add_argument("--gallery",action="store_true")
    verify(cli.parse_args())
