from PIL import Image, ImageDraw
n=1024; im=Image.new('RGBA',(n,n)); d=ImageDraw.Draw(im)
d.rounded_rectangle((32,32,n-32,n-32),230,fill=(255,98,77,255))
for i,h in enumerate((220,470,680,380,220)):
    x=n/2+(i-2)*140; d.rounded_rectangle((x-42,n/2-h/2,x+42,n/2+h/2),42,fill=(27,28,32,255))
im.save('/home/claude/dictator/dictator.ico',sizes=[(s,s) for s in (16,20,24,32,48,64,128,256)])
