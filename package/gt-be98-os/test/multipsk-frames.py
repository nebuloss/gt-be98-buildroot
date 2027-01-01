# p.py cross IF1 IF2 N | casts IF1 IF2 SECS KEY=IP...     raw frames on two interfaces of one host; answers are k=v lines
import fcntl, os, select, socket, struct, sys, time
ET = 0x88b5
def sk(i):
    s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3)); s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 << 20); s.bind((i, 0)); s.setblocking(False); return s
def mac(i): return fcntl.ioctl(socket.socket(socket.AF_INET, socket.SOCK_DGRAM), 0x8927, struct.pack('256s', i.encode()))[18:24]	# SIOCGIFHWADDR
mode, i1, i2 = sys.argv[1:4]; S = {1: sk(i1), 2: sk(i2)}; M = {1: mac(i1), 2: mac(i2)}; C = {}; run = os.urandom(6)
def drain(t, f):
    end = time.monotonic() + t
    while (w := end - time.monotonic()) > 0:
        for s in select.select(list(S.values()), [], [], w)[0]:
            try: b, a = s.recvfrom(4096)
            except BlockingIOError: continue
            if a[2] != 4: f(1 if s is S[1] else 2, b)	# 4 = sent by this host
if mode == 'cross':
    N = int(sys.argv[4]); K = {b'b12': (1, b'\xff' * 6), b'b21': (2, b'\xff' * 6), b'u12': (1, M[2]), b'u21': (2, M[1])}; C = {k: set() for k in K}
    def got(at, b):
        if len(b) >= 27 and b[12:14] == struct.pack('!H', ET) and b[14:20] == run and b[20:23] in C and at == int(b[22:23]): C[b[20:23]].add(b[23:27])
    for n in range(N):
        for k, (w, da) in K.items(): S[w].send(da + M[w] + struct.pack('!H', ET) + run + k + struct.pack('!I', n) + b'\0' * 60)
        drain(0.01, got)
    drain(1.5, got)
    for k, v in C.items(): print('%s=%d' % (k.decode(), len(v)))
else:
    A = {socket.inet_aton(a.split('=')[1]): a.split('=')[0] for a in sys.argv[5:]}; C = {(k, w): 0 for k in A.values() for w in S}; print('ready=1', flush=True)
    def got(at, b):
        if len(b) >= 34 and b[12:14] == b'\x08\0' and b[23] == 17 and b[30:34] in A: C[(A[b[30:34]], at)] += 1
    drain(float(sys.argv[4]), got)
    for (k, w), v in C.items(): print('%s%d=%d' % (k, w, v))
