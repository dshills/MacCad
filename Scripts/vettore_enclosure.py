"""The guarded production machine, bridge loader and optical gauge for Vettore."""

from math import cos, radians, tan
from nautilus import X, Y, Z, steel, silver, chrome, black, rubber, bronze, navy
from torricelli import FRONT, RED, LIME, TEAL, AMBER, TITANIUM
from volta_cell import DOWN, PEARL, WHITE, GRAPHITE, NAVY, LENS
from vettore import AZURE, RAW, ICE, DARK, RUBY
from vettore_machine import badge, readout


def swarf(s):
    # A folded apron drops chips over the bed edge onto a removable screen.
    # The return duct runs below the screen to the sump at the left end.
    apron=[(-160,678),(-205,561),(-205,556),(-160,673)]
    s.loft("Sloping splash apron",[(-448,0,0),(469,0,0)],45,steel,
           "polygon",polygon=apron,up=Y,ruled=True)
    s.block("Return duct",10,-215,514,964,42,46,GRAPHITE,4)
    s.block("Coolant sump",-480,-212,454,98,36,74,TITANIUM,5)
    for y in (-239,-176):
        s.block("Trough lip",10,y,550,970,6,24,steel,1)
    s.block("Swarf screen",10,-207.5,539,970,57,2,black)
    for k in range(-23,24):
        s.block("Screen rib",10+20*k,-207.5,544,4,57,8,TITANIUM,1)
    for x in (-452,472):
        s.block("Tray latch",x,-247,550,36,10,9,AZURE,2)


def nest(s, center, feed):
    # 120° V with replaceable tangent shoes. The profile changes with stock
    # diameter so the gripper center remains at 780 mm on both conveyors.
    angle=radians(30)
    radius=30 if feed else 27.4
    depth=2.5 if feed else 3.5
    def height(y):
        return 780-radius/cos(angle)+y*tan(angle)
    def span(name,points,finish):
        s.loft(name,[(center-25,-380,750),(center+28,-380,750)],48,finish,
               "polygon",polygon=[(y,z-750) for y,z in points],up=Y,ruled=True)
    half=[(26,742),(26,height(22)-depth-1.5),(24.5,height(22)-depth),
          (22,height(22)-depth),(3,height(3)-depth),(3,743)]
    label="Feed" if feed else "Outfeed"
    span(label+" V nest",half+[(-y,z) for y,z in half[::-1]],navy)
    for sign,side in [(1," rear"),(-1," front")]:
        shoe=[(3,height(3)-depth),(22,height(22)-depth),(22,height(22)-.9),
              (21,height(21)),(4,height(4)),(3,height(3)-1)]
        span(label+side+" shoe",[(sign*y,z) for y,z in shoe[::sign]],bronze)
    s.block(label+" end locator",center-28,-380,754,6,52,24,steel,1)


def shell(s):
    s.fixed("Cabinet",DOWN,240)
    s.feet(0,120,0,1650,544,68,1.55)
    s.block("Plinth",0,120,108,1610,564,80,black,23)
    s.block("Service base",0,120,307,1680,628,318,GRAPHITE,36)
    s.block("Chip tray",0,120,502,1680,628,72,DARK,36)
    swarf(s)
    s.block("Bed accent",0,-196,477,1576,9,16,AZURE,5,True)
    for x in [-414,414]:
        s.block("Access reveal",x,-196,310,785,10,282,black,16,True)
        s.block("Lower cabinet",x,-201,310,773,12,271,PEARL,16,True)
        s.block("Push latch",x,-209,392,127,7,25,GRAPHITE,6,True)
        for k in range(9):
            s.block("Cooling slot",x-166+k*41.5,-208,265,25,5,72,black,9,True)
    s.fixed("Shell",Y,382)
    s.block("Machine back",0,441,948,1668,108,954,GRAPHITE,22)
    for dx in [-345,345]:
        s.block("Rear liner",dx,382,810,296,10,492,TITANIUM,9,True)
    for side in [-1,1]:
        x=side*696
        s.block("Side tower",x,93,946,291,648,955,PEARL,26)
        s.block("Spindle access",x,-232,901,248,8,764,GRAPHITE,18,True)
        s.block("Spindle cover",x,-237,901,237,9,754,WHITE,15,True)
        s.block("Top band",x,-235,1353,245,12,87,DARK,12,True)
        s.block("Integration strip",x,-242,1354,215,5,9,TEAL,2,True)
        s.block("Wear strip",x-side*140,-235,897,14,16,794,AZURE,4,True)
        for h in [565,1245]:
            for u in [-101,101]:
                s.bolt((x+u,-242,h),FRONT,5)
        s.block("Service hatch",side*844,105,934,9,504,759,GRAPHITE,4)
        s.block("Side skin",side*850,105,934,7,490,743,PEARL,3)
        for i in range(12):
            s.block("Airfoil louver",side*855,99,1070+14*i,7,311,6,DARK,2)
        s.block("Compressor cap",x,88,1430,248,564,24,GRAPHITE,14)
        for k in range(10):
            s.block("Heat exchanger",x,270-k*44,1444,205,28,6,NAVY,9)
        s.block("Cell light",side*542,70,1197,16,505,26,TEAL,7)
        s.block("Daylight strip",side*533,70,1197,2,473,19,ICE)
        # A dark apron separates the coolant zone from the housing.
        s.block("Chip gutter",side*527,33,573,35,441,70,steel,6)
    s.block("Rear header",0,389,1401,1166,139,75,PEARL,14)
    s.block("Strip light",0,316,1393,1080,7,12,ICE,3,True)
    s.fixed("Shutters",X,174)
    # Door retreats into the gap between the base and the roller conveyors.
    for x in [-516,516]:
        s.block("Guard post",x,-271,759,58,46,904,DARK,9)
        s.frame(x,-291,785,27,18,831)
        for h in [536,771,1006,1170]:
            s.bolt((x,-300,h),FRONT,5)
    s.fixed("Door",Z,460)
    s.block("Guard crossbar",0,-280,527,969,10,46,GRAPHITE,5,True)
    s.block("Safety edge",0,-288,543,951,5,10,AZURE,4,True)
    s.block("Lower stile",0,-280,55,966,10,64,GRAPHITE,5,True)
    for x in [-455,455]:
        s.block("Door upright",x,-280,295.5,54,10,417,GRAPHITE,6,True)
        s.block("Smoked sidelight",x*383.5/455,-280,295.5,89,11,417,LENS,5,True)
        s.block("Guard glazing",x*174.25/455,-280,295.5,329.5,8,417,"glass")
    s.block("Guard mullion",0,-280,295.5,19,10,417,DARK,2)
    for k in range(-11,12):
        s.block("Screen edge",k*29,-286,114,15,2,3,TEAL)
    s.block("Guard badge",0,-289,520,233,7,42,black,5,True)
    badge(s,-95,-294,507,26,ICE)


def pendant(s):
    s.fixed("Pendant",FRONT,216)
    x,y,z=695,-365,1060
    s.block("Console arm",x,-277,z,106,80,101,black,8)
    s.block("Console back",x,y,z,289,106,506,GRAPHITE,23,True)
    s.block("Ceramic surround",x,-424,z,290,16,501,PEARL,22,True)
    s.block("Console bezel",x,-435,z,263,9,467,DARK,15,True)
    s.block("HMI",x,-442,z+73,241,6,287,LENS,7,True)
    badge(s,x-96,-446,z+178,19,WHITE)
    s.block("HMI rule",x,-446,z+163,214,1,3,AZURE)
    for i,num in enumerate(["054.80","048.00","001.00"]):
        h=z+126-i*33
        s.block("Data back",x,-445.7,h+8,216,1.1,27,GRAPHITE,2,True)
        s.block("Data key",x-72,-447,h+8,40,2,6,silver)
        readout(s,num,x+8,-447,h,16,TEAL)
    for i,v in enumerate([.74,.93,.55,.76,.33,.39,.47,.83,.91,.89,.86,.52,.55,.73,.38]):
        s.block("Servo power",x-99+i*14,-446,z-42+v*37,9,2,v*74,AZURE if i<11 else TEAL)
    for j in range(3):
        for i in range(9):
            p=(x-98+i*24,-441,z-90-20*j)
            s.block("Key",*p,18,9,14,AZURE if i==7 else GRAPHITE,2,True)
            s.block("Legend",p[0],-446,p[2],7,1,1.7,ICE)
    for dx,color in [(-82,RED),(-8,LIME),(39,TEAL),(86,WHITE)]:
        p=(x+dx,-441,z-185)
        if dx==-82:
            s.discs("Emergency stop",p,FRONT,[(0,7,34,AMBER),(7,25,16,rubber),(25,43,24,RED)])
        else:
            s.discs("Selector",p,FRONT,[(0,6,20,chrome),(6,15,17,black),(15,17,13,color)])
    s.fixed("Beacon",Z,115)
    s.discs("Tower lamp",(696,264,1447),Z,[(0,19,42,black),(19,78,13,chrome),(78,95,27,black),
            (95,127,27,LIME),(127,132,27,black),(132,164,27,AMBER),(164,169,27,black),
            (169,201,27,RED),(201,211,28,black)])


def belt(s,side):
    feed=side==-1
    x=-155 if feed else 213
    mid=x+side*290+(51 if feed else 0)
    s.fixed("Feed" if feed else "Outfeed",FRONT,125)
    for dx in [-244,244]:
        for y in [-321,-439]:
            a=mid+dx
            s.discs("Belt foot",(a,y,0),Z,[(0,11,28,rubber),(11,20,23,silver),(20,39,11,chrome)])
            s.frame(a,y,352,41,41,626)
            s.block("Knee bracket",a,y,664,59,49,64,GRAPHITE,5)
        s.frame(mid+dx,-380,170,36,79,37)
    s.frame(mid,-440,222,494,32,37)
    for y in [-319,-441]:
        s.block("Belt guide",mid,y,710,805 if feed else 703,31,52,GRAPHITE,4)
        s.block("Side rail",mid,y,710,793 if feed else 691,33,19,AZURE,3,True)
        for k in range(-5,6):
            s.bolt((mid+k*63,y-16.5,710),FRONT,4)
    for i in range(24 if feed else 21):
        p=(mid+(i-(11.5 if feed else 10))*33,-380,714)
        s.ring("Feed roller",-43,43,14,steel,axis=Y,base=p)
    s.block("Drive cover",mid+side*322,-380,665,108,147,65,PEARL,8)
    s.discs("Geared motor",(mid+side*322,-453,665),FRONT,[(0,8,45,steel),(8,48,39,GRAPHITE),
                (48,53,39,AZURE),(53,59,34,black)])
    s.fasteners((mid+side*322,-507,665),26,3,FRONT,6)
    for j in range(5 if feed else 1):
        center=x+j*side*90
        s.fixed("Infeed index" if feed else "Discharge",X,90)
        s.block("Pallet",center,-380,735,80,89,14,black,3)
        nest(s,center,feed)
        if j:
            s.ring("Feed billet",-25,25,30,RAW,23,X,(center,-380,780))
    s.fixed("Feed" if feed else "Outfeed",FRONT,125)
    if not feed:
        x-=21  # Measure 4 mm from the back face, outside the finger sweep.
        s.block("Inspection pedestal",x,-310,710,46,16,92,DARK,3)
        s.discs("Laser housing",(x,-297,780),FRONT,[(0,8,24,GRAPHITE,7),(8,23,24,PEARL,7),(23,25,18,AZURE,7)])
        s.fixed("Gauge",Y,92)
        s.discs("Optical probe",(x,-292,780),FRONT,[(0,37,6,chrome),(37,43,9,black),(43,45,7,RUBY)])


def bridge(s):
    s.fixed("Portal",Z,195)
    for x in [-458,470]:
        s.block("Bridge bracket",x,-362,1397,71,181,85,GRAPHITE,9)
        s.block("Support",x,-126,1397,71,294,85,PEARL,9)
        s.block("Side stay",x+(115 if x>0 else -115),-103,1397,167,96,83,PEARL,8)
    s.block("Portal beam",6,-525,1402,1007,146,112,PEARL,13,True)
    s.block("Portal band",6,-602,1405,993,10,80,GRAPHITE,8,True)
    s.block("Blue trim",6,-608,1381,986,4,7,AZURE)
    for x in [-405,-375,395,425]:
        s.bolt((x,-610,1411),FRONT,7)
    badge(s,-171,-610,1391,47,ICE)
    for x in [-282,247]:
        s.block("LED",x,-610,1409,123,3,5,TEAL,1,True)
    s.block("Track",6,-448,1410,845,8,33,TITANIUM)
    s.fixed("Bridge",Z,140)
    s.block("Traverser",-155,-435,1476,130,18,190,DARK,6)
    for sign in [-1,1]:
        x = -155+sign*45
        s.block("Linear module",x,-175,1548,34,502,71,PEARL,7)
        s.block("Y rail",x,-175,1506,21,502,13,chrome,3)
    s.block("Rotary servo",-155,101,1548,116,50,66,GRAPHITE,8)
    s.fixed("Carriage",Y,129)
    for sign in [-1,1]:
        s.block("Linear traveler",-155+sign*42,-380,1420,34,90,159,TITANIUM,5)
        s.block("Z bearing",-155+sign*37,-380,1327,28,90,27,AZURE,5)
        s.block("Cross bar",-155,-380+sign*36,1345,48,14,54,GRAPHITE,3)
    s.block("Lower guide",-155,-380+36,1317,99,13,10,AZURE,3)
    s.fixed("Ram",Z,155)
    s.block("Lift column",-155,-380,1268,38,48,364,silver,5)
    s.block("Z key",-155,-405,1265,11,3,352,DARK)
    s.block("Wrist block",-155,-380,1068,18,105,36,AZURE,4)
    s.block("Gripper",-155,-380,1038,18,115,24,GRAPHITE,4)
    for i in (-1,1):
        s.fixed("Finger A" if i==-1 else "Finger B",(0,i,0),83)
        # The soft pad faces inward. Only the compliant pad reaches the work.
        s.block("Finger",-155,-380+i*50,997,18,8,58,chrome,1)
        s.block("Grip pad",-155,-380+i*44,990,20,4,23,black,1)
        s.bolt((-146,-380+i*46,1014),X,3)


def enclosure(s):
    shell(s)
    pendant(s)
    for side in [-1,1]:
        belt(s,side)
    bridge(s)
    s.shot("Vettore",(0,-88,761),1035,-68,19,lightRotation=-9,exposure=.81,
           fillIntensity=98,gradientStart="#030814",gradientEnd="#436489")
    s.shot("Operator",(0,-94,746),997,-89,11)
    s.shot("Spindles",(0,0,793),478,-79,15)
    s.shot("Grip",(-185,-374,869),203,-57,23)
    s.shot("Tooling",(-155,0,800),74,-62,16)
    s.shot("Console",(695,-409,989),287,-73,14)
    s.shot("Inspection",(274,-375,794),205,-123,14)
    s.shot("Service",(0,-35,743),1261,-61,25,explodedPercent=81)
