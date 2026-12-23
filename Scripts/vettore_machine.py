"""Twin spindle machine kinematics and editable Vettore machinery."""
from math import cos, sin, pi

from nautilus import X, Y, Z, angles, add, steel, chrome, silver, black
from torricelli import LEFT, FRONT, TEAL, TITANIUM, BRASS, digits, strokes
from volta_cell import DOWN, GRAPHITE, NAVY, PEARL, WHITE, ORANGE
from vettore import AZURE, ICE, DARK, PAD

# Main, sub and turret each have their own machine reference. Compensating
# axes return the frame to the base before starting the next kinematic branch.
TURRET_RADIUS = 255


def program(s, main, travel, z, cutting, full):
    x0=main+25
    x1=x0+travel
    home=main+travel/2+25+(104 if full else 0)
    s.axis("Main spindle",X,(0,3600),(main,0,z),True)
    s.axis("Sub spindle",LEFT,(0,travel),(main+50+travel,0,z))
    if cutting:
        s.axis("Spindle datum",LEFT,(0,3600),(0,0,z),True)
        s.axis("Saddle",X,(-360,650),(home,0,z))
        s.axis("Turret slide",DOWN,(0,165),(home,0,z+156+TURRET_RADIUS))
        s.axis("Turret",X,(0,360),(home,0,z+156+TURRET_RADIUS),True)
    if full:
        s.axis("Tool datum",LEFT,(0,360),(home,0,z+156+TURRET_RADIUS),True)
        s.axis("Retract datum",Z,(0,165),(home,0,z))
        s.axis("Bed datum",LEFT,(-350,350),(home,0,z))
        s.axis("Bridge",X,(0,400),(x0,-380,z+520))
        s.axis("Carriage",Y,(0,435),(x0,-380,z+420))
        s.axis("Ram",DOWN,(0,222),(x0,-380,z+305))
        s.tip=(x0,-380,z+210)
    else:
        s.tip=(home,0,z+156) if cutting else (main+50+travel,0,z)
    for j,name in enumerate(("Jaw","Sub")):
        for i,a in enumerate(angles(3,pi/2),1):
            s.slide(f"{name} {i}",(0,-cos(a),-sin(a)),16,j)
    s.slide("Sub carriage",LEFT,travel)
    if full:
        s.slide("Finger A",Y,16,11)
        s.slide("Finger B",FRONT,16,11)
        s.slide("Door",Z,540)
        s.slide("Infeed index",X,90)
        s.slide("Gauge",FRONT,65)
        s.slide("Discharge",X,110)
    jaw=lambda t:{f"Jaw {i}":t for i in range(1,4)}
    sub=lambda t:{f"Sub {i}":t for i in range(1,4)}
    grip=lambda t:{"Finger A":t,"Finger B":t}
    def loader(x,y,h):
        return {"Bridge":x-x0,"Carriage":y+380,"Ram":210-h}
    def head(x,height,index,angle,offset=0):
        kw={"Main spindle":angle,"Spindle datum":angle,"Saddle":x-home+offset,
            "Turret slide":156-height,"Turret":index}
        if full:
            kw.update({"Bed datum":x-home,"Retract datum":156-height,"Tool datum":index})
        return kw
    if full:
        s.step("Reach feed",.65,loader(x0,-380,0))
        s.step("Pick blank",.25,grip(12),carry=11,emit="loaded")
        s.step("Lift blank",.55,loader(x0,-380,166),wait="loaded")
        s.step("Enter cell",.9,loader(x0+55,0,166))
        s.step("Infeed index",.8,{"Infeed index":90})
        s.step("Line up",.63,loader(x0+55,0,0))
        s.step("Seat in main",.34,loader(x0,0,0))
    s.step("Clamp",.35,jaw(10),carry=0,emit="seated")
    if full:
        s.step("Unclasp",.24,grip(0),wait="seated")
        s.step("Lift fingers",.48,loader(x0,0,166))
        s.step("Clear door",.72,loader(x0,-380,210),emit="clear")
        s.step("Close door",.8,{"Door":540},wait="clear",emit="enclosed")
    if cutting:
        # Each indexed insert reaches the same bottom dead center. For boring
        # the projecting tool tip is 70 mm left of the holder.
        passes=[
            ("Face",48,30,48,0,360,1),
            ("Turn",48,27.4,8,27.4,720,1.35),
            ("Bore",48,24,0,24,1080,1.42),
            ("Groove",37,26,35,26,1260,.63),
            ("Lip",48,26.4,43,26.4,1440,.7),
            ("Thread",47,26.4,43,26.4,2880,1.53)]
        angle=0
        for i,(name,start,rs,end,re,finish,seconds) in enumerate(passes):
            index=i*30
            x=main+start+(70 if i==2 else 0)
            y=main+end+(70 if i==2 else 0)
            s.step("Index "+name.lower(),.8 if i==0 else .38,head(x,140,index,angle))
            if i==2:
                s.step("Approach bore",.35,head(x+10,140,index,angle))
                s.step("Align bore",.48,head(x+10,rs,index,angle))
            s.step("Touch "+name.lower(),.25 if i==2 else .5,head(x,rs,index,angle),
                   wait="enclosed" if i==0 and full else "seated")
            s.step(name,seconds,head(y,re,index,finish))
            angle=finish
            if i==2:
                y=x+10
                s.step("Withdraw bar",.48,head(y,rs,index,angle))
            s.step("Lift "+name.lower(),.47,head(y,140,index,angle))
        s.step("Park turret",.6,head(home-104 if full else home,156,180,angle),emit="parked")
    p = -104 if full else 0
    def transfer(offset):
        return {"Sub spindle":offset,"Sub carriage":offset,**({"Saddle":offset+p,"Bed datum":p} if full else {"Saddle":offset} if cutting else {})}
    s.step("Advance sub",1.35,transfer(travel),wait="parked" if cutting else "seated")
    s.step("Sub clamp",.38,sub(13.6 if cutting else 10),carry=1,emit="synchronized")
    s.step("Main release",.35,jaw(0),wait="synchronized")
    s.step("Withdraw sub",1.45,transfer(0),emit="transferred")
    if cutting:
        s.step("Index finish",.55,head(main+travel,140,180,2880))
        s.step("Touch finish",.45,head(main+travel,27.4,180,2880))
        s.step("Finish",.8,head(main+travel+8,27.4,180,3240))
        s.step("Lift finish",.4,head(main+travel+8,156,180,3240))
        s.step("Home turret",.75,head(home+p,156,180,3240),emit="machined")
    if full:
        # Park the traverser by the feed belt before crossing to the other spindle.
        s.step("Open door",.8,{"Door":0},wait="machined")
        s.step("Move to unload",.8,loader(x1,-380,210))
        s.step("Enter unload",.82,loader(x1,0,166))
        s.step("Approach barrel",.63,loader(x1,0,0))
        s.step("Recover barrel",.3,grip(14.6),carry=11)
        s.step("Sub release",.35,sub(0))
        s.step("Free shoulder",.42,loader(x1-60,0,0))
        s.step("Lift barrel",.56,loader(x1-60,0,166))
        s.step("Deliver",.9,loader(x1,-380,166))
        s.step("Return sub",.8,transfer(91))
        s.step("Lower to gauge",.57,loader(x1,-380,0))
        s.step("Release barrel",.3,grip(0),carry=-1,emit="ready")
        s.step("Clear gauge",.68,loader(x1,-380,210),wait="ready")
        s.step("Inspect",.67,{"Gauge":15.6})
        s.step("Retract probe",.54,{"Gauge":0})
        s.step("Engage belt",.25,carry=len(s.axes)+len(s.slides)-1)
        s.step("Discharge",1.2,{"Discharge":110})
        s.step("Return loader",1.1,loader(x0,-380,210))


def bed(s,main,travel,z,full):
    center=main+25+travel/2
    width=travel+566
    s.fixed("Bed",DOWN,145)
    s.block("Mineral bed",center,0,z-200,width,342,84,DARK,21)
    s.block("Way guard",center,0,z-153,width-37,302,10,GRAPHITE,4)
    for y in [-109,109]:
        s.block("Linear race",center,y,z-140,width-60,28,16,chrome,1)
        s.block("Guide insert",center,y,z-130,width-60,20,4,steel)
        for i in range(-6,7):
            s.ring("Guide bolt",0,1,4,black,base=(center+i*52,y,z-132))
    s.discs("Ball screw",(center,0,z-130),X,[(-width/2+51,width/2-51,13,chrome)])
    for i in range(-15,16):
        s.ring("Ball return",-1.3,1.3,13.3,steel,axis=X,base=(center+9*i,0,z-130))
    for side in [-1,1]:
        x=main if side<0 else main+50+travel
        orientation=X if side<0 else LEFT
        s.fixed("Headstock" if side<0 else "Sub carriage",(side,0,0),180)
        b=x+side*157
        for y in [-109,109]:
            s.block("Runner block",b,y,z-120,129,47,16,GRAPHITE,3)
            s.block("Seal",b,y,z-113,133,48,4,AZURE,2)
        s.block("Saddle casting",b,0,z-101,156,281,20,steel,7)
        s.block("Servo housing",b,0,z-3,146,239,201,PEARL,27)
        s.block("Spindle panel",b,-122,z,118,7,157,GRAPHITE,14,True)
        s.block("Cooling detail",b,-126,z,108,3,147,WHITE,12,True)
        for h in range(-48,49,12):
            s.block("Intake",b,-128,z+h,82,2,5,NAVY,2,True)
        s.discs("Motor cover",(x,0,z),orientation,[(-264,-251,71,black),(-251,-243,75,AZURE),
                                                 (-243,-228,89,GRAPHITE),(-87,-81,94,black)])
        s.fixed("Main spindle" if side<0 else "Sub spindle",(side,0,0),100)
        s.bearing((x,0,z),orientation,compact=True)
        for i,a in enumerate(angles(3,pi/2),1):
            radial=(0,cos(a),sin(a))
            s.fixed(("Jaw " if side<0 else "Sub ")+str(i),radial,46)
            s.jaw((x,0,z),orientation,radial,40,7,detailed=False,recessed=s.model!=350)
    if not full:
        s.fixed("Bed",DOWN,145)
        s.feet(center,0,z-270,width,340,28,.7)
        s.block("Bed seal",center,-172,z-189,width-30,4,8,AZURE,2,True)
        s.block("Nameplate",center,-176,z-214,196,4,31,GRAPHITE,3,True)
        badge(s,center-74,-179,z-224,20,ICE)


def badge(s,x,y,z,h,color):
    glyphs=["04 1.50 34","34 04 00 30 / 02 2.52","04 34 / 1.54 1.50","04 34 / 1.54 1.50",
            "10 20 31 33 24 14 03 01 10","00 04 24 33 2.51 01 / 1.51 30","34 04 00 30 / 02 2.52"]
    for glyph in glyphs:
        for line in glyph.split(" / "):
            path=[(x+float(t[:-1])*h/4,y,z+float(t[-1])*h/4) for t in line.split()]
            for start,end in zip(path,path[1:]):
                s.loft("Vettore lettering",[start,end],h*.117,color)
        x+=h*1.07


def readout(s,value,x,y,z,h,finish=TEAL):
    for char in value:
        if char==".":
            s.ring("Decimal",0,.28,1.2,finish,axis=FRONT,base=(x,y,z))
            x+=.25*h
            continue
        for segment in digits[int(char)]:
            path=[(x+int(t[0])*h/4,y,z+int(t[1])*h/2) for t in strokes[segment].split()]
            s.loft("Display segment",path,h*.085,finish)
        x+=h*.82


def turret(s,x,z):
    c=(x,0,z+156+TURRET_RADIUS)
    s.fixed("Saddle",Y,115)
    s.block("Cross slide",x-118,288,c[2]-43,90,28,352,GRAPHITE,10)
    for off in [-148,-88]:
        s.block("Ram ways",x+off,263,c[2]-43,23,22,334,chrome,2)
    s.fixed("Turret slide",Y,185)
    s.block("Toolpost ram",x-124,234,c[2]+18,92,36,129,PEARL,13,True)
    s.block("Index housing",x-115,96,c[2],72,240,93,TITANIUM,13)
    s.discs("Index barrel",c,X,[(-81,-59,62,black),(-59,-49,66,chrome)])
    s.fixed("Turret",X,132)
    s.discs("Twelve tool turret",c,X,[(-48,-41,124,steel,75),(-41,-32,128,GRAPHITE,71),
            (-32,22,139,TITANIUM,71),(22,25,137,black,71),(25,29,134,AZURE,71),
            (29,32,128,silver,71),(32,39,118,GRAPHITE,71),(-49,39,68,TITANIUM),(39,50,68,TITANIUM),
            (50,55,60,DARK),(55,60,45,AZURE),(60,61,34,black),(61,63,27,silver)])
    s.fasteners(add(c,X,39),102,5,X,12)
    for i,a in enumerate(angles(12)):
        # Right-hand indexing by +30° brings the next tool to bottom dead center.
        radial=(0,-sin(a),-cos(a))
        tangent=(0,cos(a),-sin(a))
        p=lambda r,dx=0,u=0:add(add(add(c,radial,r),X,dx),tangent,u)
        dx=-21 if i==6 else 21
        if i==2:
            dx=60
        s.span("Tool station",p(133),p(163),77,62,DARK,X)
        s.span("Station insert",p(163),p(167),68,54,steel,X)
        s.span("Station stripe",p(146,39),p(151,39),2,58,AZURE if i<7 else ORANGE,X)
        for t in [-18,18]:
            s.bolt(p(157,39,t),X,4)
        if i==2:
            s.span("Boring holder",p(167),p(251),18,21,steel,X)
            s.span("Boring head",p(251),p(268),18,22,GRAPHITE,X)
            s.ring("Boring bar",0,61,6,TITANIUM,axis=X,base=p(263,-70))
            s.ring("Boring insert",0,6,5.8,PAD,axis=X,base=p(261,-70))
        elif i<7:
            s.span("Tool shank",p(167,dx),p(238,dx),16,18,TITANIUM,X)
            s.span("Insert seat",p(238,dx),p(248,dx),18,15,black,X)
            s.span("Carbide insert",p(247,dx),p(254,0),3,1.1,PAD,tangent)
            s.span("Insert nose",p(253),p(254.8),1.65,2,PAD,X)
            s.bolt(p(242,dx+9),X,3)
        else:
            s.discs("Driven head",p(167),radial,[(0,17,17,TITANIUM),(17,20,18,AZURE),
                      (20,26,14,black),(26,35,11,silver),(35,52,4+1.2*(i%3),BRASS)])
    x=29 if z else x
    s.fixed("Tool bridge",Y,160)
    s.block("Turret rail",x,384,c[2]-47,706,75,334,GRAPHITE,20,True)
    for dz in [-123,24]:
        s.block("Tool guide",x,343,c[2]+dz,686,8,23,chrome,2)
    for j in range(-16,17):
        s.block("Accordion cover",x+19*j,332,c[2]-46,9,10,79,TITANIUM,2)
    s.ring("Turret screw",-345,345,10,steel,axis=X,base=(x,321,c[2]+69))


def machine(s):
    full=s.model==353
    cutting=s.model!=350
    main=-180 if full else 0
    z=780 if full else 0
    travel=368 if full else 250
    mid=main+25+travel/2
    s.cylinder((main,-380 if full else 0,z),X)
    bed(s,main,travel,z,full)
    if cutting:
        if not full:
            s.fixed("Column",Y,146)
            s.block("Foot extension",mid,259,z-196,708,217,77,GRAPHITE,8)
            for q in [-291,291]:
                s.block("Bed upright",mid+q,360,z+42,100,81,489,PEARL,14)
                s.block("Column band",mid+q,316,z+26,80,7,359,DARK,3)
                s.block("Vertical accent",mid+q,311,z+26,16,4,328,AZURE)
        turret(s,mid+(104 if full else 0),z)
    program(s,main,travel,z,cutting,full)
    if full:
        from vettore_enclosure import enclosure
        enclosure(s)
    elif cutting:
        s.shot("Argento",(146,36,165),609,-63,16)
        s.shot("Barrel",(11,0,22),115,-57,18)
        s.shot("Counterspindle",(264,0,19),133,-124,15)
        s.shot("Turret",(155,0,400),311,-29,12)
    else:
        s.shot("Transfer",(150,0,-81),372,-61,23)
        s.shot("Main",(0,0,0),111,-43,14)
        s.shot("Handoff",(136,0,-24),236,-93,9)
        s.shot("Travel",(150,0,-30),476,-44,22,explodedPercent=77)
