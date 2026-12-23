#!/usr/bin/env python3
"""Falco Pro. Rebuild in a fresh directory using native features and named interfaces."""
import argparse
import json
from pathlib import Path
from math import atan2, sin, cos, hypot, radians, pi
from uuid import UUID

import nautilus
from nautilus import X, Y, Z, add, angles, uid, black, steel
from falco import Falco, carbon, ti, alloy, orange, graphite

NS = UUID('3fabc3cf-962f-4a5a-abe7-b4c81b8e794e')
MODEL = '355 Falco Pro.maccad'
BLUE = 'cobaltMetallic'
BRASS = 'turnedBrass'


class Pro(Falco):
    hingeX = 51

    def loft(self,name,*args,**kw):
        if name in {'Hinge','Spar cap','Socket'} or name.endswith(' spar'):
            return
        return super().loft(name,*args,**kw)

    def camera(self):
        self.group='Pitch cradle'
        center=(0,-67,-12)
        yaw=self.drive("Pan isolation",None,Z,(0,-56,6),(1,0,0))
        self.joints[yaw]['swing']=10
        self.ring("Yaw bearing",0,4,12,black,7,Z,(0,-56,3))
        self.ring("Yaw trim",0,1,12.3,orange,7,Z,(0,-56,6))
        self.pad("Bridge",0,-55,1,51,13,4,4,ti)
        roll=self.drive("Roll isolation",yaw,Y,center,(-1,0,0))
        self.joints[roll]['swing']=8
        self.ring("Roll drive",0,5,12,alloy,5,Y,(0,-48,-12))
        self.ring("Roll hub",0,1,11,black,4,Y,(0,-43,-12))
        self.pad("Back plate",0,-45,-17,51,4,18,1.8,graphite)
        undo=self.drive("Roll correction",roll,Y,center,(1,0,0))
        self.joints[undo]['swing']=8
        self.ring("Roll encoder",0,1,5,orange,3,Y,(0,-43,-12))
        level=self.drive("Pan correction",undo,Z,(0,-56,6),(-1,0,0))
        self.joints[level]['swing']=10
        self.ring("Pan encoder",0,1,7,alloy,4,Z,(0,-56,3))
        super().camera()
        self.joints[level+1]['parent']=level

    def views(self):
        base=super().views()
        def shot(name,center,h,yaw,pitch):
            return dict(name=name,id=uid("view "+name),pose={**base[0]["pose"],"center":center,
                "scale":h/(310*1.14),"yaw":radians(yaw),"pitch":radians(pitch)})
        views=[shot('Falco Pro',[0,-7,14],177,-61,27),
               shot('Pivot',[-60,-54,12],29,-121,39),
               shot('Motor service',[-137,-109,19],46,-55,34),
               shot('Flight deck',[0,6,29],83,-57,59),
               shot('Stabilizer',[0,-63,-7],46,-53,-11)]
        return views + base[1:]

    def bind(self,field,expr,*names):
        self.features[-1].setdefault('expressions',[]).append(dict(field={field:{}},
            formula=dict(text=expr,lengthUnit="mm",parameterBindings={k:uid(k) for k in names})))

    def join(self,base,*tools,op="union"):
        b=self.bodies[base]
        def ref(j):
            bid=self.bodies[j]['id']
            src=next(f for f in reversed(self.features) if any(o['bodyId']==bid for o in f['outputs']))
            return dict(kind="body",role="target" if j==base else "tool",bodyId=bid,featureId=src['id'])
        inputs=[ref(j) for j in (base,*tools)]
        self.feature(b['name']+' '+op,"boolean",dict(operation=op))
        self.features[-1].update(inputs=inputs,outputs=[dict(bodyId=b['id'],disposition='update',provenanceKey='target/'+b['id'])])
        self.consumed.update(self.bodies[j]['id'] for j in tools)

    def arm(self,s,f):
        side=("Port" if s<0 else "Starboard")+(" fore" if f<0 else " aft")
        p=(s*self.hingeX,f*48,10)
        motor=(s*(137 if f<0 else 132),f*109,10)
        angle=atan2(f*61,motor[0]-p[0])
        direction=(cos(angle),sin(angle),0)
        length=hypot(motor[0]-p[0],61)
        self.joint=None
        self.group=side+" anchor"
        self.explode[self.group]=(Z,48)
        def ring(name,a,b,r,material,inner=0,base=p):
            self.ring(side+' '+name,a,b,r,material,inner,base=base)
            return len(self.bodies)-1
        for k,z in enumerate((-10,7)):
            ear=ring(('lower' if not k else 'upper')+' lug',z,z+3,10,ti)
            self.pad(side+" rail "+str(k),s*39,f*48,10+z,25,15,3,2,ti)
            self.join(ear,len(self.bodies)-1)
            self.join(ear,ring('journal hole',z-1,z+4,4.06,steel),op='cut')
        self.group=side+' pivot'
        self.explode[self.group]=(Z,86)
        pin=ring('FP8 pin',-10,10.2,4,steel)
        self.bind('diameter','pin_diameter','pin_diameter')
        head=ring('pin head',10,12,6,alloy)
        groove=ring('retaining land',-11,-9.9,3.8,steel)
        tail=ring('lead',-12,-10.9,4,steel)
        self.bind('diameter','pin_diameter','pin_diameter')
        self.join(pin,head,groove)
        self.join(pin,tail)
        self.ring(side+' hex key',10.6,13,1.8,black,base=p,profile='polygon',
                  polygon=[(1.73*cos(a),1.73*sin(a)) for a in angles(6)],up=X)
        self.join(pin,len(self.bodies)-1,op="cut")
        ring('head marking',12,12.08,5,orange,4.3)
        clip=ring('RC8 clip',-10.85,-10.05,5.3,black,3.8)
        self.loft(side+' clip gap',[add(p,Z,t) for t in (-11,-10)],12,black,'polygon',up=X,
                  polygon=[(0,0),(7,-2.0072),(7,2.0072)])
        self.join(clip,len(self.bodies)-1,op="cut")
        for idx,z in enumerate([-7,6]):
            ring('FS8 spacer '+str(idx+1),z,z+1,7,BRASS,4.1)
        self.joint=next(i for i,j in enumerate(self.joints) if j['name']==side+' hinge')
        self.group=side+' bearing'
        self.explode[self.group]=((0,0,-1),60)
        ring('sleeve',-5.95,5.95,6,BRASS,4.03)
        self.bind('amount','(12 mm - sleeve_bore) / 2','sleeve_bore')
        self.group=side
        carrier=ring('carrier',-5.95,5.95,11,BLUE)
        self.pad(side+' socket',*add(p,direction,16)[:2],4.05,21,15,11.9,2,BLUE,angle)
        self.join(carrier,len(self.bodies)-1)
        self.join(carrier,ring('bearing seat',-7,7,6,steel),op='cut')
        def radial(name,a,b,r,mat,idr=0):
            self.ring(side+' '+name,a,b,r,mat,idr,axis=direction,base=p)
            return len(self.bodies)-1
        self.join(carrier,radial('tube pocket',12,30,5.05,steel),op='cut')
        radial('carbon tube',12,length-17,5,carbon,3.7)
        for i,(a,b,r,mat) in enumerate([(26.5,28.7,5.9,orange),(28.7,30,5.7,alloy),
                                          (length-33,length-31,6,orange),(length-31,length-17,6.4,ti)]):
            radial('ferrule '+str(i+1),a,b,r,mat,5)
        for j in range(2):
            q=add(p,direction,15+j*8)
            ring('clamp screw '+str(j+1),5.95,7.45,2.3,steel,base=q)
            ring('clamp drive '+str(j+1),7.45,7.55,1.2,black,base=q)
        # Four removable screws per pod. Two clearance plates and a blind
        # receiving pocket. Leave actual thread geometry out of the assembly.
        plates=[i for i,b in enumerate(self.bodies)
                if b['name'].startswith("Motor mount") and b['id'] in self.groups[side]][:3]
        assert len(plates)==3
        for i,a in enumerate(angles(4,pi/4)):
            q=add(motor,(cos(a),sin(a),0),9.5)
            for k,j in enumerate(plates):
                hole=ring(f'motor drill {i}.{k}',-14,-3,1.1 if k<2 else 1.02,steel,base=q)
                self.join(j,hole,op="cut")
            bolt=ring(f'motor screw {i+1}',-14.8,-13,2,ti,base=q)
            self.join(bolt,ring(f'motor shank {i}',-13.2,-3.5,1,ti,base=q))
            self.ring(side+f' drive {i}',-15,-13.8,1,black,base=q,profile='polygon',
                      polygon=[(.95*cos(a),.95*sin(a)) for a in angles(6)],up=X)
            self.join(bolt,len(self.bodies)-1,op="cut")
        self.joint=None


    def construct(self):
        model=super().construct()
        model['documentId']=str(NS)
        self.consumed=set()
        for f in (-1,1):
            for s in (-1,1):
                self.arm(s,f)
        self.group="Airframe"
        for s in (-1,1):
            side='Port' if s<0 else 'Starboard'
            self.pad(side+" battery latch rail",s*19.3,12,44,3,50,4,1,graphite)
            self.pad(side+" latch tab",s*18.8,24,48,6,14,3.4,1.2,orange)
            for i in range(4):
                self.pad(side+" release rib "+str(i),s*18.8,19.5+3*i,51.4,4.4,1,0.5,.35,black)
            self.pad(side+" skid shoe",s*26,53,-33,8,30,2,2,ti)
            shoe=len(self.bodies)-1
            skid=next(i for i,b in enumerate(self.bodies) if b['name']==('Skid' if s<0 else 'Skid · 2'))
            for t in (-1,1):
                q=(s*26,53+12.5*t,0)
                for j in (skid,shoe):
                    self.ring(side+f" skid bore {t}.{j}",-37,-30,1.08,steel,base=q)
                    self.join(j,len(self.bodies)-1,op="cut")
                self.ring(side+" skid screw "+str(t),-37,-36,1.8,steel,base=q)
                self.ring(side+" skid stem "+str(t),-36.1,-31.1,1,steel,base=q)
                self.join(len(self.bodies)-2,len(self.bodies)-1)
        self.pad("Power inlet",0,60,39,23,7,7,2,black)
        for i in range(6):
            self.ring("Spring contact "+str(i+1),0,3,1,BRASS,axis=Y,base=(-7.5+3*i,63.5,43))
        for name,value in [('pin_diameter',8),('sleeve_bore',8.06)]:
            model['parameterIdentities'][name]=uid(name)
            model['parameters'].append(dict(name=name,kind='length',formula=dict(text=f'{value} mm',lengthUnit='mm')))
        for members in [*[j['bodies'] for j in self.joints],*self.groups.values()]:
            members[:]=[b for b in members if b not in self.consumed]
        model['explodedView']=self.package()['explodedView']
        cid=lambda k:uid('component '+k)
        model['components']=[dict(id=cid(k),name=k) for k in ['Root',*self.groups]]
        owners={b:cid(k) for k,ids in self.groups.items() for b in ids}
        for i,feat in enumerate(self.features):
            if feat['outputs']:
                owner=owners.get(feat['outputs'][0]['bodyId'],cid('Root'))
                feat['componentId']=owner
                if feat['type']=='spatial':
                    self.features[i-1]['componentId']=owner
        for b in self.bodies:
            if b['appearance']=='pearlWhite':
                b['appearance']=BLUE
        ids={b['name']:b['id'] for b in self.bodies}
        model['shopDrawings']=[dict(bodyId=ids["Port fore "+k],sectionAxis="y",sectionFraction=.5,
                                    centerMarks=True,isometricView=True,hiddenEdges=True,
                                    **({} if k=="carrier" else dict(shaftDimensions=True,turningAxis="z")))
                               for k in ['FP8 pin','carrier','sleeve','FS8 spacer 1']]
        model['assemblyDrawing']=dict(title="Falco Pro · Pivot service",number="FP-355",organization="MacCad",
            drawnBy="",checkedBy="",axis="y",stationMM=-48,fraction=.5,offsets={},revisions=[])
        # Persistent rim references captured from maccad_precision on these
        # two occurrences. The host exercise verifies resolution after rebuild.
        rims=[("FP8 pin","shaft","b66ef71d1e91db2215b99339e8821312d313a7bff30714f17630d67d4913ec55"),
              ("sleeve","hole","f79858877287be850aff2d919308ca626d260f7404b441f1a385eb1693de8d8e")]
        model['manufacturingDefinitions']=[
            dict(id=uid("inspect "+name),bodyID=ids["Port fore "+name],name="Pivot "+name,
                 rim="shape/"+key,datums=[],control="position",condition=condition,toleranceMM=.02,
                 raMicrometers=.8,deviationsMM=[-.01,.01]) for name,condition,key in rims]
        model['factory']=setups(ids)[0]
        return model


def setups(ids):
    """Stock frames coincide with the designs. Secondary operations have separate setups."""
    def step(name,kind,start,end,d,verify=True,**extra):
        cut=dict(kind=kind,start=start,end=end)
        if kind in ('mill','drill'):
            cut.update(radius=d/2)
        return dict(name=name,station="Cut",seconds=3,cut=cut,verifyEndDiameter=verify,
                    tool=dict(name=name,diameter=d,reach=24,**extra))

    def gauge(name,start,direction,nominal):
        return dict(name=name,station="Gauge",seconds=1,
                    probe=dict(start=start,direction=direction,nominal=nominal,tolerance=.01))

    def job(name,origin,blank,*ops,axis=Z,radial=X):
        return dict(body=ids['Port fore '+name],origin=origin,axis=axis,radial=radial,blank=blank,
                    operations=ops)

    pin=job('FP8 pin',[-51,-48,-2],dict(diameter=12,length=24),
            step("Vettore · Finish journal","turn",[4,0,0],[4,0,22],2),
            step("RC8 seat","groove",[3.8,0,1.1],[3.8,0,2],.8),
            gauge("Check journal radius",[10,0,12],[-1,0,0],6),
            gauge("Check retaining land",[10,0,1.5],[-1,0,0],6.2))
    spacer=job('FS8 spacer 1',[-51,-48,3],dict(diameter=16,insideDiameter=7,length=1,minimumWallMM=2.8),
               step("Torricelli · Finish outside","turn",[7,0,1],[7,0,0],2),
               step("Finish spacer bore","bore",[4.1,0,1],[4.1,0,0],4),
               gauge("Check thrust washer",[0,0,.5],[1,0,0],4.1))
    # Separate indexed studies. Each starts with its own local envelope,
    # so their volumes must never be summed as one cumulative cut.
    direction=(-86/hypot(86,61),-61/hypot(86,61),0)
    center=(-51,-48,10)
    seat=job('carrier',add(center,Z,-5.95),dict(width=54,depth=24,length=11.9),
             step("Galvani · Seat","drill",[0,0,12],[0,0,0],12,accessWidth=12),
             gauge("Sleeve seat",[0,0,6],[1,0,0],6),radial=direction)
    socket=job('carrier',add(center,direction,11),dict(width=15,depth=11.9,length=15.5),
               step("Galvani · Tube socket","mill",[0,0,16],[0,0,1],10.1,accessWidth=10.1),
               gauge("Carbon socket",[0,0,5],[1,0,0],5.05),axis=direction,radial=Z)
    return pin,spacer,seat,socket


if __name__=='__main__':
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument('output',type=Path)
    args=cli.parse_args()
    nautilus.NAMESPACE=NS
    model=Pro().construct()
    args.output.mkdir()
    (args.output/'manifest.json').write_text(json.dumps(model,ensure_ascii=False,separators=(',',':'),sort_keys=True)+'\n')
    print(len(model['bodies']),'body records',len(model['features']),'features')
