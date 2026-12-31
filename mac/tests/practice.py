# Stands in for Google during the tests. Usage: practice.py <folder>
import json,base64,time,os,sys,subprocess,threading,asyncio,websockets
from http.server import *
D=sys.argv[1]
def has(n): return os.path.exists(D+'/'+n)
def note(s): open(D+'/log','a').write(s+'\n')
class H(BaseHTTPRequestHandler):
    def log_message(s,*a): pass
    def out(s,code,o):
        r=json.dumps(o).encode(); s.send_response(code); s.send_header('content-length',str(len(r))); s.end_headers(); s.wfile.write(r)
    def do_GET(s):
        p=D+'/update/'+s.path.split('/')[-1]
        if not os.path.exists(p): return s.out(404,{})
        b=open(p,'rb').read(); s.send_response(200); s.send_header('content-length',str(len(b))); s.end_headers(); s.wfile.write(b)
    def do_POST(s):
        b=json.loads(s.rfile.read(int(s.headers['content-length'])))
        if 'tts' in s.path:
            t=b['contents'][0]['parts'][0]['text']; note('tts '+json.dumps(b['generationConfig'])+' '+t)
            if has('novoice'): return s.out(500,{})
            subprocess.run(['say','-o',D+'/v.wav','--data-format=LEI16@24000',t]); return s.out(200,{'candidates':[{'content':{'parts':[{'inlineData':{'mimeType':'audio/wav','data':base64.b64encode(open(D+'/v.wav','rb').read()).decode()}}]}}]})
        sy=b['systemInstruction']['parts'][0]['text']; ps=b['contents'][0]['parts']
        kinds=[list(p)[0] if 'text' in p else p['inlineData']['mimeType'] for p in ps]
        note(f"{s.path} {kinds} {sy[:28]}")
        for p in ps:
            if 'inlineData' in p: open(D+'/got.'+p['inlineData']['mimeType'].split('/')[1],'wb').write(base64.b64decode(p['inlineData']['data']))
        time.sleep(.6)
        if has('badkey'): return s.out(400,{'error':{'status':'API_KEY_INVALID'}})
        if sy.startswith('You turn'): t='Hi Mark, the cabinets are ready.\nCan you come by on Wednesday at 3 PM?'
        elif sy.startswith('The text between'): t=ps[0]['text'].split('\n',1)[1].rsplit('\n',1)[0] if not has('proof') else 'Hi Mark, the cabinets are ready for you. Can you come by on Wednesday at 3 PM?'
        elif sy.startswith('The speaker'): t='Hey Mark! Good news, your cabinets are all done.'
        elif sy.startswith('The picture'): t='Sure, Wednesday works for me!'
        elif sy.startswith('Summarize'): t='The kitchen for Mark is ready, and he can come on Wednesday at 3 PM. He still owes EC$ 4,500, which is due before the handles are fitted. He wants black handles.'
        elif sy.startswith('Someone sent'): t='Yes, it is ready! Come by any time.'
        elif sy.startswith('Rewrite'): t='['+sy.split('New tone: ')[1].split(' ')[0].strip(',.')+'] Mark, your cabinets are ready.\n\nCome by Wednesday at 3 PM. \U0001F44D'
        else: t='OK'
        s.out(200,{'candidates':[{'content':{'parts':[{'text':'hmm','thought':True},{'text':t}]}}]})
S=[("hi mark um the cabins are reddy for you now","Hi Mark, the cabinets are ready for you now."),("can you come by on tuesday no wait wednesday at three","Can you come by on Wednesday at 3 PM?")]
async def h(ws):
    async def snd(d): await ws.send(json.dumps(d).encode())
    note('live '+str(await ws.recv())[:300])
    if has('livebad'): await ws.close(1008,'model not found'); return
    await asyncio.sleep(.3); await snd({'setupComplete':{}})
    n=0; seg=0; words=0
    async for r in ws:
        r=json.loads(r)['realtimeInput']
        if 'audio' in r:
            n+=len(base64.b64decode(r['audio']['data']))
            if seg<len(S) and n/32000 > .8+(0.22*words)+seg*2.6:
                words+=1; full=S[seg][0].split(); w=full[:words]
                if words>=6: w=[{'cabins':'cabinets','reddy':'ready'}.get(x,x) for x in w]
                if words<=len(full): await snd({'serverContent':{'interimInputTranscription':{'text':' '.join(w)}}})
                else: await asyncio.sleep(.1); await snd({'serverContent':{'inputTranscription':{'text':S[seg][1]}}}); seg+=1; words=0
        elif r.get('audioStreamEnd'):
            await asyncio.sleep(.25)
            if words and seg<len(S): await snd({'serverContent':{'inputTranscription':{'text':S[seg][1]}}})
            await snd({'serverContent':{'turnComplete':True}})
async def main():
    async with websockets.serve(h,'127.0.0.1',8766): await asyncio.Future()
threading.Thread(target=ThreadingHTTPServer(('127.0.0.1',8765),H).serve_forever,daemon=True).start()
asyncio.run(main())
