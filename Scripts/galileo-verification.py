"""Generate the independent reference sheet for Galileo with ReportLab."""
from pathlib import Path
from reportlab.pdfgen.canvas import Canvas
from reportlab.lib.units import mm
from reportlab.lib.pagesizes import A4
from reportlab.lib.colors import HexColor
from math import atan2, pi

dest = Path(__file__).resolve().parents[1] / "Examples/drawings/383-observatory-base.pdf"
c = Canvas(str(dest), pagesize=A4, invariant=True)
c.setTitle("Galileo  /  Observatory base  /  Verification reference")
c.scale(mm, mm)
ink, teal, gray, mist = [HexColor(n) for n in ("#132E43", "#006A72", "#496475", "#EAF4F5")]

def note(x, y, s, size=9, color=ink, bold=False, center=False):
    c.setFont("Helvetica-Bold" if bold else "Helvetica", size / mm)
    c.setFillColor(color)
    (c.drawCentredString if center else c.drawString)(x, y, s)

def pen(color=ink, w=.3):
    c.setLineWidth(w)
    c.setStrokeColor(color)

def arrow(x,y,X,Y):
    c.saveState()
    c.translate(x,y)
    c.rotate(atan2(Y-y,X-x)*180/pi)
    p=c.beginPath()
    p.moveTo(0,0)
    p.lineTo(3.1,.55)
    p.lineTo(3.1,-.55)
    p.close()
    c.setFillColor(teal)
    c.drawPath(p, stroke=0, fill=1)
    c.restoreState()

def dim(x,y,X,Y):
    c.line(x,y,X,Y)
    arrow(x,y,X,Y)
    arrow(X,Y,x,y)

def ring(x,y,r):
    pen()
    c.circle(x,y,r)
    pen(gray,.15)
    c.setDash([3,.7,.5,.7])
    c.line(x-r-2,y,x+r+2,y)
    c.line(x,y-r-2,x,y+r+2)
    c.setDash()

note(14,281,"MACCAD    /    GALILEO",10,teal,True)
note(155,281,"G 383     /     REV A     /     01",9,gray,True)
note(14,266,"Observatory base",24,ink,True)
note(139,267,"VERIFICATION REFERENCE",9,gray,True)
pen(teal,.55)
c.line(14,260,196,260)
pen()
c.roundRect(40,119.5,130,115,9)
ring(105,177,18)
for x in (52,158):
    for y in (131.5,222.5): ring(x,y,2.75)
pen(teal,.2)
for x in (40,170):c.line(x,228,x,247)
for y in (119.5,234.5):c.line(27,y,47,y)
dim(40,245,170,245)
note(105,247,"X 260 ±0.20",11,teal,True,True)
dim(29,119.5,29,234.5)
c.saveState()
c.translate(26,177)
c.rotate(90)
note(0,0,"Y 230 ±0.20",11,teal,True,True)
c.restoreState()
for x,y,u,v,X in ((117.73,189.73,134,206,178),(156.06,133.44,139,150,104)):
    c.line(x,y,u,v)
    c.line(u,v,X,v)
    arrow(x,y,u,v)
note(135,208,"CENTER Ø72 ±0.05",10,teal,True)
note(106,152,"4 x Ø11 ±0.10",10,teal,True)
note(40,111,"PLAN     /     XY",8,gray,True)
pen()
c.rect(40,82,130,11)
pen(gray,.18)
c.setDash([2,1])
for x in (49.25,54.75,87,123,155.25,160.75):c.line(x,82,x,93)
c.setDash()
pen(teal,.2)
for y in (82,93):c.line(172,y,179,y)
dim(177,82,177,93)
note(164,97,"Z 22 ±0.10",10,teal,True)
note(40,74,"ELEVATION     /     XZ",8,gray,True)
c.setFillColor(mist)
c.roundRect(14,29,182,33,2,fill=1,stroke=0)
note(20,53,"REVIEW SCOPE",9,teal,True)
note(20,45,"Compare the three overall spans and the center and mounting diameters.",10)
note(20,38,"Verify hole locations, corner profiles and fit separately before fabrication.",10)
pen(gray,.2)
c.line(14,22,196,22)
note(14,14,"PART  /  GALILEO MOUNT",8,gray,True)
note(98,14,"SCALE  1:2    /    A4",8,gray,True)
note(152,14,"DIMENSIONS IN MM",8,gray,True)
c.showPage()
c.save()
