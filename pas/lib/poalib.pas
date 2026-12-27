{ libpoa: POA as a shared library with a C interface (poa.h), for archivers
  and other programs. Ported from PPA's pas/lib/ppalib.pas (itself shaped
  as PJA's libpja).

    pas/lib/build.sh <out dir>   -> poa.so / poa.dll / poa.dylib

  poa_compress and poa_decompress are poaformat's PoaEncode (verified by
  decoding it back) and PoaDecode: a .poa. The filter is C (poafilter.c),
  and calls back here for memory and for the codec on each Ogg file it
  finds. The same file is a 7-Zip / 7-Zip-zstd plugin: the functions 7-Zip
  looks for (GetNumberOfMethods, GetMethodProperty, CreateDecoder,
  CreateEncoder, CreateObject, GetModuleProp) are poa7z.c's, exported from
  here.

  No exception leaves the library: every export catches them and returns
  an error code. }
library poa;

{$mode objfpc}{$H+}

uses
  {$ifdef unix}cthreads,{$endif}{$ifdef windows}poaheap,{$endif}
  poalast, Classes, SysUtils, poathread, poacpu, poaformat, poacm, poaflnat, poasysinfo, pjamodel, poaogg, poavpk, poavb6, poaima;

{$L poafilter.o}
{$L poa7z.o}

const
  POA_OK = 0;
  POA_E_NOT_TAKEN = 1;
  POA_E_DATA = 2;
  POA_E_MEMORY = 3;
  POA_E_ARG = 6;
  POA_E_VERSION = 7;
  { poa_decompress's own cap on an original's size }
  MAX_ORIGINAL = QWord(1) shl 31;
  VERSION_TEXT: PChar = 'poa ' + POA_VERSION;

type
  {$packrecords c}
  { poafilter.c's job_t: a file to compress, or a stream to decompress }
  TJob = record
    input: PByte;
    size, expected: SizeUInt;
    output: PByte;
    outSize: SizeUInt;
    ok, threads: LongInt;
    done: LongInt;
    { decoding, not ok: 1 when the stream is of a later version
      (POA_E_VERSION), 2 when there was no memory for it (POA_E_MEMORY) }
    cause: LongInt;
  end;
  PJob = ^TJob;
  { poafilter.c's host_t }
  THost = record
    alloc: function(size: SizeUInt): Pointer; cdecl;
    release: procedure(p: Pointer); cdecl;
    poolOpen: function(threads, packing: LongInt): Pointer; cdecl;
    poolSubmit: procedure(pool: Pointer; job: PJob); cdecl;
    poolWait: procedure(pool: Pointer; job: PJob); cdecl;
    poolClose: procedure(pool: Pointer); cdecl;
    flacExtent: function(p: PByte; n: SizeUInt; eof: LongInt; x: Pointer): PtrInt; cdecl;
  end;
  {$packrecords default}
  TReadFn = function(ctx, buf: Pointer; size: SizeUInt): PtrInt; cdecl;
  TWriteFn = function(ctx: Pointer; buf: Pointer; size: SizeUInt): LongInt; cdecl;

procedure poafilter_host(constref h: THost); cdecl; external;
function poafilter_encode(read: TReadFn; readCtx: Pointer; write: TWriteFn; writeCtx: Pointer;
  threads: LongInt): LongInt; cdecl; external;
function poafilter_decode(read: TReadFn; readCtx: Pointer; write: TWriteFn; writeCtx: Pointer;
  threads: LongInt): LongInt; cdecl; external;

type
  { poa7z.c's host7z_t }
  THost7z = record
    bstr: function(bytes: Pointer; len: LongWord): Pointer; cdecl;
    alloc: function(size: SizeUInt): Pointer; cdecl;
    release: procedure(p: Pointer); cdecl;
    threads: LongInt;
  end;
  { 7-Zip's calling convention for its exports and interfaces }
  HRESULT = LongInt;

procedure poa7z_host(constref h: THost7z); cdecl; external;
function poa7z_GetNumberOfMethods(n: PLongWord): HRESULT; cdecl; external;
function poa7z_GetMethodProperty(index, prop: LongWord; v: Pointer): HRESULT; cdecl; external;
function poa7z_CreateDecoder(index: LongWord; iid: Pointer; out obj: Pointer): HRESULT; cdecl; external;
function poa7z_CreateEncoder(index: LongWord; iid: Pointer; out obj: Pointer): HRESULT; cdecl; external;
function poa7z_CreateObject(clsid, iid: Pointer; out obj: Pointer): HRESULT; cdecl; external;
function poa7z_GetModuleProp(prop: LongWord; v: Pointer): HRESULT; cdecl; external;

{$ifdef windows}
function SysAllocStringByteLen(s: Pointer; len: LongWord): Pointer; stdcall; external 'oleaut32.dll';

function MakeBstr(bytes: Pointer; len: LongWord): Pointer; cdecl;
begin
  Result := SysAllocStringByteLen(bytes, len);
end;
{$else}
function malloc(size: SizeUInt): Pointer; cdecl; external 'c';

{ 7-Zip's BSTR outside Windows (CPP/Common/MyWindows.cpp): from malloc, a
  32-bit byte count, the bytes, and two zero bytes; 7-Zip frees it }
function MakeBstr(bytes: Pointer; len: LongWord): Pointer; cdecl;
var p: PByte;
begin
  p := malloc(SizeUInt(len) + 4 + 4);
  if p = nil then Exit(nil);
  PLongWord(p)^ := len;
  Result := p + 4;
  if len > 0 then Move(bytes^, Result^, len);
  FillChar((p + 4 + len)^, 4, 0);
end;
{$endif}

function DoAlloc(size: SizeUInt): Pointer;
begin
  try
    Result := GetMem(size);
  except
    Result := nil;
  end;
end;

function HostAlloc(size: SizeUInt): Pointer; cdecl;
begin
  if ThreadReady then Result := DoAlloc(size) else Result := nil;
end;

{ on a thread that never was here and cannot be now, the block is lost: the
  process is not }
{ On Windows giving a block back needs none of the thread's variables, and
  must not wait for a thread being started: a host may do it from a DLL's
  way out, holding the lock the new thread needs }
procedure HostRelease(p: Pointer); cdecl;
begin
  if (p <> nil) {$ifdef unix} and ThreadReady {$endif} then FreeMem(p);
end;

{ bytes -> a fresh buffer for the caller, nil when there is no memory; one
  byte more, so that an empty result is not a null pointer }
function Hand(const b: TBytes; out output: PByte; out outSize: SizeUInt): Boolean;
begin
  outSize := Length(b);
  output := HostAlloc(outSize + 1);
  Result := output <> nil;
  if Result and (outSize > 0) then Move(b[0], output^, outSize);
end;

function InBytes(input: PByte; size: SizeUInt): TBytes;
begin
  Result := nil;
  SetLength(Result, size);
  if size > 0 then Move(input^, Result[0], size);
end;

{ PJA's codec (the covers' JPEGs) keeps its models in threadvars, about
  18 MB, which nothing frees when a host's thread ends: given back at the
  end of every call that may have used them (as PPA's libppa does). Of
  the Vorbis models, which any thread may use next, 2 stay; after a sound
  of poa_vorbis_*, as many as there are sounds at once (VB6_KEPT) }
procedure GiveBackModels(keep: Integer = 2);
begin
  try
    Vb6Trim(keep);
    ReleaseThreadModels;
  except
  end;
end;

{ a caller's thread count: 1 to 64, as the 7-Zip plugin takes them; the
  filter keeps 8 jobs a thread, and a count past that would overflow }
function Threads1to64(threads: LongInt): LongInt;
begin
  if threads < 1 then Result := 1
  else if threads > 64 then Result := 64
  else Result := threads;
end;

const
  MAX_EXTENT = 256 shl 20;      { poafilter.c's MAX_FILE }

{ Where the native FLAC file at p ends (poafilter.c's flac_extent): the
  walk is poaflnat's, and x, a TFlnWalk, keeps where it got to. An error
  is a file not found, never an exception into C. }
function FlacExtent(p: PByte; n: SizeUInt; eof: LongInt; x: Pointer): PtrInt; cdecl;
begin
  try
    if n > MAX_EXTENT then n := MAX_EXTENT;
    Result := FlacNativeWalk(p, SizeInt(n), eof <> 0, PFlnWalk(x)^);
  except
    Result := 0;
  end;
end;

{ POA's .poa of a, verified: decoded back and compared. False when POA
  does not take it (not Ogg) or does not make it smaller. }
function EncodeVerified(const a: TBytes; out c: TBytes; threads: LongInt): Boolean;
var st: TPoaStats; back: TBytes; verified: Boolean;
begin
  Result := False;
  verified := False;
  if threads > 1 then c := PoaEncodeVerified(a, st, verified)
  else c := PoaEncode(a, st);
  if ((st.Pages = 0) and not st.Native) or (Length(c) >= Length(a)) or (c[5] and POA_FLAG_STORED <> 0) then Exit;
  if verified then Exit(True);
  back := PoaDecode(c);
  Result := (Length(back) = Length(a)) and ((Length(a) = 0) or CompareMem(@back[0], @a[0], Length(a)));
end;

{ one of the filter's jobs. Encoding: the Ogg file as a .poa, not ok when
  POA does not take it. Decoding: the file back, of `expected` bytes. }
procedure RunJob(var j: TJob; packing: Boolean; threads: Integer);
var b: TBytes; c: TBytes;
begin
  j.output := nil; j.outSize := 0; j.ok := 0; j.cause := 0;
  try
    if packing then begin
      if not EncodeVerified(InBytes(j.input, j.size), b, threads) then Exit;
    end else begin
      c := InBytes(j.input, j.size);
      if PoaIsPoa(c) and (c[4] > POA_FORMAT) then begin j.cause := 1; Exit; end;
      { damaged, and known before taking the memory it asks for }
      if PoaIsPoa(c) and (LEtoN(Unaligned(PQWord(@c[6])^)) <> QWord(j.expected)) then Exit;
      try
        b := PoaDecode(c);
      except
        on EPoaFormat do Exit;
      end;
      if QWord(Length(b)) <> QWord(j.expected) then Exit;
    end;
    if Hand(b, j.output, j.outSize) then j.ok := 1
    else if not packing then j.cause := 2;
  except
    { a damaged stream was said above; the rest is a system with no memory,
      threads or SSE2 to give, as in poa_decompress }
    if j.output <> nil then FreeMem(j.output);
    j.output := nil; j.ok := 0;
    if not packing then j.cause := 2;
  end;
end;

type
  { the filter's pool: threads that take the jobs in the order they come
    and run them; the filter waits for each one in its own order. Joined
    with TJoinThread.Join: TThread.WaitFor on the host's main thread took
    up to 100 ms per worker (pea found it in PEA's library), so every
    poa_filter_encode or _decode lasted at least 100 ms }
  TPool = class;
  TPoolThread = class(TJoinThread)
    pool: TPool;
    procedure Execute; override;
  end;
  TPool = class
    lock: TRTLCriticalSection;
    work, finished: PRTLEvent;
    queue: array of PJob;
    head, count: Integer;
    stop, packing: Boolean;
    workers: array of TPoolThread;
    function Take(out j: PJob): Boolean;
  end;

{ the next job, or nil; False when the pool is closing and nothing is left }
function TPool.Take(out j: PJob): Boolean;
begin
  EnterCriticalSection(lock);
  j := nil;
  if head < count then begin j := queue[head]; Inc(head); end;
  if head = count then begin head := 0; count := 0; end;
  Result := (j <> nil) or not stop;
  LeaveCriticalSection(lock);
end;

procedure TPoolThread.Execute;
var j: PJob;
begin
  while pool.Take(j) do
    if j = nil then RTLEventWaitFor(pool.work, 20)
    else begin
      RunJob(j^, pool.packing, j^.threads);
      InterLockedExchange(j^.done, 1);
      RTLEventSetEvent(pool.finished);
    end;
  GiveBackModels;
end;

function OpenPool(threads, packing: LongInt): Pointer; cdecl;
var p: TPool; k: Integer;
begin
  Result := nil;
  { 7-Zip's way in comes straight here }
  if not ThreadReady then Exit;
  p := nil;
  try
    threads := Threads1to64(threads);
    p := TPool.Create;
    InitCriticalSection(p.lock);
    p.work := RTLEventCreate;
    p.finished := RTLEventCreate;
    p.packing := packing <> 0;
    { more than the filter keeps at once (8 a thread) }
    SetLength(p.queue, 16 * threads + 64);
    SetLength(p.workers, threads);
    { a thread the system refuses (a host at its limit): the pool goes on
      with the ones it gave; with none, the failure below }
    for k := 0 to threads - 1 do begin
      try
        p.workers[k] := TPoolThread.Create(True);
      except
        on EThread do begin
          if k = 0 then raise;
          SetLength(p.workers, k);
          Break;
        end;
      end;
      p.workers[k].pool := p;
      p.workers[k].Start;
    end;
    Result := p;
  except
    { the workers started before the failure: stopped and freed, or they
      would wait on a pool nobody holds }
    if p <> nil then begin
      p.stop := True;
      for k := 0 to High(p.workers) do
        if p.workers[k] <> nil then begin
          RTLEventSetEvent(p.work);
          if not p.workers[k].Suspended then p.workers[k].Join;
          p.workers[k].Free;
        end;
      if p.work <> nil then RTLEventDestroy(p.work);
      if p.finished <> nil then RTLEventDestroy(p.finished);
      DoneCriticalSection(p.lock);
      p.Free;
    end;
    Result := nil;
  end;
end;

procedure SubmitJob(pool: Pointer; job: PJob); cdecl;
var p: TPool;
begin
  p := TPool(pool);
  EnterCriticalSection(p.lock);
  { room by moving down those that wait, never by asking for memory: an
    error has no way out from here, under the lock and called from C }
  if (p.count = Length(p.queue)) and (p.head > 0) then begin
    Dec(p.count, p.head);
    if p.count > 0 then Move(p.queue[p.head], p.queue[0], p.count * SizeOf(PJob));
    p.head := 0;
  end;
  if p.count = Length(p.queue) then begin
    { not with the filter's counts: done here, on this thread }
    LeaveCriticalSection(p.lock);
    RunJob(job^, p.packing, 1);
    InterLockedExchange(job^.done, 1);
    Exit;
  end;
  p.queue[p.count] := job;
  Inc(p.count);
  LeaveCriticalSection(p.lock);
  RTLEventSetEvent(p.work);
end;

procedure WaitJob(pool: Pointer; job: PJob); cdecl;
begin
  while InterLockedCompareExchange(job^.done, 1, 1) = 0 do
    RTLEventWaitFor(TPool(pool).finished, 20);
end;

procedure ClosePool(pool: Pointer); cdecl;
var p: TPool; k: Integer;
begin
  p := TPool(pool);
  EnterCriticalSection(p.lock);
  p.stop := True;
  LeaveCriticalSection(p.lock);
  for k := 0 to High(p.workers) do begin
    RTLEventSetEvent(p.work);
    p.workers[k].Join;
    p.workers[k].Free;
  end;
  RTLEventDestroy(p.work);
  RTLEventDestroy(p.finished);
  DoneCriticalSection(p.lock);
  p.Free;
end;

function poa_version: PChar; cdecl;
begin
  Result := VERSION_TEXT;
end;

{ poa_compress and poa_decompress run the codec on the caller's thread;
  with threads > 1 poa_compress checks the result on a second one.
  out and outSize are pointers, not out parameters, so that a null one is
  an error and not a crash. }
function DoCompress(input: PByte; size: SizeUInt; output: PPByte; outSize: PSizeUInt;
  threads: LongInt): LongInt;
var c: TBytes;
begin
  if (output = nil) or (outSize = nil) then Exit(POA_E_ARG);
  output^ := nil; outSize^ := 0;
  if (input = nil) and (size > 0) then Exit(POA_E_ARG);
  try
    { not Ogg, empty, not made smaller, or (a bug) not given back: the
      caller keeps the bytes its own way }
    try
      if not EncodeVerified(InBytes(input, size), c, threads) then Exit(POA_E_NOT_TAKEN);
      if Hand(c, output^, outSize^) then Result := POA_OK else Result := POA_E_MEMORY;
    finally
      GiveBackModels;
    end;
  except
    on EPoaFormat do Result := POA_E_NOT_TAKEN;
    else Result := POA_E_MEMORY;
  end;
end;

function DoDecompress(input: PByte; size: SizeUInt; output: PPByte; outSize: PSizeUInt;
  maxSize: SizeUInt; threads: LongInt): LongInt;
var c, original: TBytes; cap, declared: QWord; i: Integer;
begin
  if (output = nil) or (outSize = nil) then Exit(POA_E_ARG);
  output^ := nil; outSize^ := 0;
  if (input = nil) and (size > 0) then Exit(POA_E_ARG);
  cap := MAX_ORIGINAL;
  if (maxSize > 0) and (maxSize < cap) then cap := maxSize;
  try
    c := InBytes(input, size);
    if not PoaIsPoa(c) then Exit(POA_E_DATA);
    if c[4] > POA_FORMAT then Exit(POA_E_VERSION);
    declared := 0;
    for i := 7 downto 0 do declared := (declared shl 8) or c[6 + i];
    if declared > cap then Exit(POA_E_MEMORY);
    try
      try
        original := PoaDecode(c);
      except
        on EPoaFormat do Exit(POA_E_DATA);
      end;
    finally
      GiveBackModels;
    end;
    if Hand(original, output^, outSize^) then Result := POA_OK else Result := POA_E_MEMORY;
  except
    Result := POA_E_MEMORY;
  end;
end;

{ Vorbis packets without Ogg (FMOD's FSB5): the packets go in an Ogg of
  poavpk's, and that Ogg through POA. The .poa is compared before it is
  given: decoded back, the same packets. }
function DoVorbisCompress(channels: LongInt; rate, setupCrc: LongWord; setup: PByte; setupSize: SizeUInt;
  block0, block1: LongInt; packets: PByte; sizes: PLongWord; count: SizeUInt;
  output: PPByte; outSize: PSizeUInt; threads: LongInt): LongInt;
var su, ogg, c: TBytes; pk, pkBack: TPacketList; i: SizeUInt; pos, total: QWord;
begin
  if (output = nil) or (outSize = nil) then Exit(POA_E_ARG);
  output^ := nil; outSize^ := 0;
  if ((setup = nil) and (setupSize > 0)) or ((sizes = nil) and (count > 0)) then Exit(POA_E_ARG);
  if (count > 0) and (packets = nil) then
  begin
    for i := 0 to count - 1 do if sizes[i] > 0 then Exit(POA_E_ARG);
  end;
  if (channels < 1) or (channels > 255) or (rate = 0) then Exit(POA_E_ARG);
  if count > MAX_ORIGINAL then Exit(POA_E_MEMORY);
  if block0 = 0 then block0 := 256;
  if block1 = 0 then block1 := 2048;
  try
    try
      if setupSize > 0 then
        su := InBytes(setup, setupSize)
      else if not PoaDictSetup(setupCrc, su) then
        Exit(POA_E_NOT_TAKEN);
      if count = 0 then Exit(POA_E_NOT_TAKEN);
      total := 0;
      for i := 0 to count - 1 do total := total + sizes[i];
      if total > MAX_ORIGINAL then Exit(POA_E_MEMORY);
      SetLength(pk, count);
      pos := 0;
      for i := 0 to count - 1 do
      begin
        SetLength(pk[i], sizes[i]);
        if sizes[i] > 0 then Move(packets[pos], pk[i][0], sizes[i]);
        pos := pos + sizes[i];
      end;
      if not VpkToOgg(channels, rate, block0, block1, su, pk, ogg) then Exit(POA_E_NOT_TAKEN);
      { the Ogg holds these packets (a bug here would lose them), and the
        .poa gives that Ogg back byte for byte (EncodeVerified): so it
        gives these packets back }
      if not VpkFromOgg(ogg, pkBack) or (Length(pkBack) <> Length(pk)) then Exit(POA_E_NOT_TAKEN);
      for i := 0 to count - 1 do
        if (Length(pkBack[i]) <> Length(pk[i]))
          or ((Length(pk[i]) > 0) and not CompareMem(@pkBack[i][0], @pk[i][0], Length(pk[i]))) then
          Exit(POA_E_NOT_TAKEN);
      if not EncodeVerified(ogg, c, threads) then Exit(POA_E_NOT_TAKEN);
      { no larger than the packets themselves }
      if QWord(Length(c)) >= total then Exit(POA_E_NOT_TAKEN);
      if Hand(c, output^, outSize^) then Result := POA_OK else Result := POA_E_MEMORY;
    finally
      GiveBackModels(VB6_KEPT);
    end;
  except
    on EPoaFormat do Result := POA_E_NOT_TAKEN;
    else Result := POA_E_MEMORY;
  end;
end;

function DoVorbisDecompress(input: PByte; size: SizeUInt; packets: PPByte; packetsSize: PSizeUInt;
  sizes: Pointer; count: PSizeUInt; maxSize: SizeUInt; threads: LongInt): LongInt;
var c, original, flat: TBytes; cap, declared: QWord; i: Integer; pk: TPacketList; j, pos: SizeUInt;
    sz: PLongWord;
begin
  if (packets = nil) or (packetsSize = nil) or (sizes = nil) or (count = nil) then Exit(POA_E_ARG);
  packets^ := nil; packetsSize^ := 0; PPointer(sizes)^ := nil; count^ := 0;
  if (input = nil) and (size > 0) then Exit(POA_E_ARG);
  { the Ogg around the packets is larger than they are: the cap is on it }
  cap := MAX_ORIGINAL;
  if (maxSize > 0) and (maxSize < cap) then cap := maxSize + maxSize div 8 + 65536;
  try
    c := InBytes(input, size);
    if not PoaIsPoa(c) then Exit(POA_E_DATA);
    if c[4] > POA_FORMAT then Exit(POA_E_VERSION);
    declared := 0;
    for i := 7 downto 0 do declared := (declared shl 8) or c[6 + i];
    if declared > cap then Exit(POA_E_MEMORY);
    try
      try
        original := PoaDecode(c);
      except
        on EPoaFormat do Exit(POA_E_DATA);
      end;
    finally
      GiveBackModels(VB6_KEPT);
    end;
    if not VpkFromOgg(original, pk) then Exit(POA_E_DATA);
    original := nil;
    pos := 0;
    for j := 0 to High(pk) do pos := pos + SizeUInt(Length(pk[j]));
    if (maxSize > 0) and (pos > maxSize) then Exit(POA_E_MEMORY);
    flat := nil;
    SetLength(flat, pos);
    pos := 0;
    for j := 0 to High(pk) do
    begin
      if Length(pk[j]) > 0 then Move(pk[j][0], flat[pos], Length(pk[j]));
      pos := pos + SizeUInt(Length(pk[j]));
    end;
    sz := HostAlloc(SizeUInt(Length(pk)) * 4 + 4);
    if sz = nil then Exit(POA_E_MEMORY);
    for j := 0 to High(pk) do sz[j] := Length(pk[j]);
    if not Hand(flat, packets^, packetsSize^) then
    begin
      HostRelease(sz);
      Exit(POA_E_MEMORY);
    end;
    PPointer(sizes)^ := sz;
    count^ := Length(pk);
    Result := POA_OK;
  except
    Result := POA_E_MEMORY;
  end;
end;

{ IMA ADPCM without a container (FMOD's FSB5, mode 7): a stream of
  poaima's, decoded and compared before it is given }
function DoImaCompress(channels: LongInt; input: PByte; size: SizeUInt; output: PPByte; outSize: PSizeUInt): LongInt;
var a, c, back: TBytes;
begin
  if (output = nil) or (outSize = nil) then Exit(POA_E_ARG);
  output^ := nil; outSize^ := 0;
  if (input = nil) and (size > 0) then Exit(POA_E_ARG);
  if channels < 1 then Exit(POA_E_ARG);
  if size > MAX_ORIGINAL then Exit(POA_E_MEMORY);
  try
    a := InBytes(input, size);
    if not ImaEncode(a, channels, c) then Exit(POA_E_NOT_TAKEN);
    back := ImaDecode(c);
    if (Length(back) <> Length(a)) or not CompareMem(@back[0], @a[0], Length(a)) then Exit(POA_E_NOT_TAKEN);
    back := nil;
    if Hand(c, output^, outSize^) then Result := POA_OK else Result := POA_E_MEMORY;
  except
    on EPoaFormat do Result := POA_E_NOT_TAKEN;
    else Result := POA_E_MEMORY;
  end;
end;

function DoImaDecompress(input: PByte; size: SizeUInt; output: PPByte; outSize: PSizeUInt; maxSize: SizeUInt): LongInt;
var c, a: TBytes; cap: QWord;
begin
  if (output = nil) or (outSize = nil) then Exit(POA_E_ARG);
  output^ := nil; outSize^ := 0;
  if (input = nil) and (size > 0) then Exit(POA_E_ARG);
  cap := MAX_ORIGINAL;
  if (maxSize > 0) and (maxSize < cap) then cap := maxSize;
  try
    c := InBytes(input, size);
    if QWord(ImaSize(c)) > cap then Exit(POA_E_MEMORY);
    a := ImaDecode(c);
    if Hand(a, output^, outSize^) then Result := POA_OK else Result := POA_E_MEMORY;
  except
    on EPoaFormat do Result := POA_E_DATA;
    on EImaVersion do Result := POA_E_VERSION;
    else Result := POA_E_MEMORY;
  end;
end;

procedure poa_free(p: Pointer); cdecl;
begin
  HostRelease(p);
end;

function DoFilterEncode(read: TReadFn; readCtx: Pointer; write: TWriteFn; writeCtx: Pointer;
  threads: LongInt): LongInt;
begin
  try
    Result := poafilter_encode(read, readCtx, write, writeCtx, Threads1to64(threads));
  except
    Result := POA_E_MEMORY;
  end;
end;

function DoFilterDecode(read: TReadFn; readCtx: Pointer; write: TWriteFn; writeCtx: Pointer;
  threads: LongInt): LongInt;
begin
  try
    Result := poafilter_decode(read, readCtx, write, writeCtx, Threads1to64(threads));
  except
    Result := POA_E_MEMORY;
  end;
end;

{ the way in for each: ThreadReady (poalast) before anything that uses the
  thread's variables - a try, a string, a dynamic array: hence these few
  lines around the functions that do the work }
function poa_compress(input: PByte; size: SizeUInt; output: PPByte; outSize: PSizeUInt;
                      threads: LongInt): LongInt; cdecl;
begin
  if output <> nil then output^ := nil;
  if outSize <> nil then outSize^ := 0;
  if not ThreadReady then Exit(POA_E_MEMORY);
  Result := DoCompress(input, size, output, outSize, threads);
end;

function poa_decompress(input: PByte; size: SizeUInt; output: PPByte; outSize: PSizeUInt;
                        maxSize: SizeUInt; threads: LongInt): LongInt; cdecl;
begin
  if output <> nil then output^ := nil;
  if outSize <> nil then outSize^ := 0;
  if not ThreadReady then Exit(POA_E_MEMORY);
  Result := DoDecompress(input, size, output, outSize, maxSize, threads);
end;

function poa_vorbis_compress(channels: LongInt; rate, setupCrc: LongWord; setup: PByte; setupSize: SizeUInt;
                             block0, block1: LongInt; packets: PByte; sizes: PLongWord; count: SizeUInt;
                             output: PPByte; outSize: PSizeUInt; threads: LongInt): LongInt; cdecl;
begin
  if output <> nil then output^ := nil;
  if outSize <> nil then outSize^ := 0;
  if not ThreadReady then Exit(POA_E_MEMORY);
  Result := DoVorbisCompress(channels, rate, setupCrc, setup, setupSize, block0, block1, packets, sizes, count, output, outSize, threads);
end;

function poa_vorbis_decompress(input: PByte; size: SizeUInt; packets: PPByte; packetsSize: PSizeUInt;
                               sizes: Pointer; count: PSizeUInt; maxSize: SizeUInt; threads: LongInt): LongInt; cdecl;
begin
  if packets <> nil then packets^ := nil;
  if packetsSize <> nil then packetsSize^ := 0;
  if sizes <> nil then PPointer(sizes)^ := nil;
  if count <> nil then count^ := 0;
  if not ThreadReady then Exit(POA_E_MEMORY);
  Result := DoVorbisDecompress(input, size, packets, packetsSize, sizes, count, maxSize, threads);
end;

function poa_ima_compress(channels: LongInt; input: PByte; size: SizeUInt; output: PPByte; outSize: PSizeUInt;
                          threads: LongInt): LongInt; cdecl;
begin
  if output <> nil then output^ := nil;
  if outSize <> nil then outSize^ := 0;
  if not ThreadReady then Exit(POA_E_MEMORY);
  Result := DoImaCompress(channels, input, size, output, outSize);
end;

function poa_ima_decompress(input: PByte; size: SizeUInt; output: PPByte; outSize: PSizeUInt;
                            maxSize: SizeUInt; threads: LongInt): LongInt; cdecl;
begin
  if output <> nil then output^ := nil;
  if outSize <> nil then outSize^ := 0;
  if not ThreadReady then Exit(POA_E_MEMORY);
  Result := DoImaDecompress(input, size, output, outSize, maxSize);
end;

function poa_filter_encode(read: TReadFn; readCtx: Pointer; write: TWriteFn; writeCtx: Pointer;
                           threads: LongInt): LongInt; cdecl;
begin
  if not ThreadReady then Exit(POA_E_MEMORY);
  Result := DoFilterEncode(read, readCtx, write, writeCtx, threads);
end;

function poa_filter_decode(read: TReadFn; readCtx: Pointer; write: TWriteFn; writeCtx: Pointer;
                           threads: LongInt): LongInt; cdecl;
begin
  if not ThreadReady then Exit(POA_E_MEMORY);
  Result := DoFilterDecode(read, readCtx, write, writeCtx, threads);
end;

{ the 7-Zip plugin's exports: STDAPI, __stdcall on Windows x86 }
function GetNumberOfMethods(n: PLongWord): HRESULT; {$ifdef windows}stdcall{$else}cdecl{$endif};
begin
  Result := poa7z_GetNumberOfMethods(n);
end;

function GetMethodProperty(index, prop: LongWord; v: Pointer): HRESULT; {$ifdef windows}stdcall{$else}cdecl{$endif};
begin
  Result := poa7z_GetMethodProperty(index, prop, v);
end;

function CreateDecoder(index: LongWord; iid: Pointer; out obj: Pointer): HRESULT; {$ifdef windows}stdcall{$else}cdecl{$endif};
begin
  Result := poa7z_CreateDecoder(index, iid, obj);
end;

function CreateEncoder(index: LongWord; iid: Pointer; out obj: Pointer): HRESULT; {$ifdef windows}stdcall{$else}cdecl{$endif};
begin
  Result := poa7z_CreateEncoder(index, iid, obj);
end;

function CreateObject(clsid, iid: Pointer; out obj: Pointer): HRESULT; {$ifdef windows}stdcall{$else}cdecl{$endif};
begin
  Result := poa7z_CreateObject(clsid, iid, obj);
end;

function GetModuleProp(prop: LongWord; v: Pointer): HRESULT; {$ifdef windows}stdcall{$else}cdecl{$endif};
begin
  Result := poa7z_GetModuleProp(prop, v);
end;

var host: THost; host7z: THost7z;

exports
  poa_version, poa_compress, poa_decompress, poa_free, poa_filter_encode, poa_filter_decode,
  poa_vorbis_compress, poa_vorbis_decompress, poa_ima_compress, poa_ima_decompress,
  GetNumberOfMethods, GetMethodProperty, CreateDecoder, CreateEncoder, CreateObject, GetModuleProp;

begin
  IsMultiThread := True;
  { a call takes and leaves some 3 MB of small blocks: most are not given
    back to the system and asked for again each time, while the thread
    lives. Not more than 8 (4 is FreePascal's): what a thread of the host
    keeps is lost if the library is unloaded before the thread ends }
  MaxKeptOSChunks := 8;
  host.alloc := @HostAlloc;
  host.release := @HostRelease;
  host.poolOpen := @OpenPool;
  host.poolSubmit := @SubmitJob;
  host.poolWait := @WaitJob;
  host.poolClose := @ClosePool;
  host.flacExtent := @FlacExtent;
  poafilter_host(host);
  host7z.bstr := @MakeBstr;
  host7z.alloc := @HostAlloc;
  host7z.release := @HostRelease;
  { 7-Zip on 32 bits: fewer, each file's model takes about 60 MB }
  host7z.threads := CpuCount;
  if host7z.threads > 8 then host7z.threads := 8;
  if (SizeOf(Pointer) = 4) and (host7z.threads > 2) then host7z.threads := 2;
  poa7z_host(host7z);
end.
