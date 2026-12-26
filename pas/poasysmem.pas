unit poasysmem;

{ Memory from the system, not from FreePascal's heap: for what stays from
  one file to the next and any thread may use. A block of the heap belongs
  to the thread that took it: kept after that thread ends (a host's, in
  libpoa), the system does not get it back even when the library goes. }

{$I poa.inc}

interface

{ zeros, aligned to a page: what is never touched takes no memory }
function SysZeros(size: SizeUInt): PByte;
procedure SysRelease(p: PByte; size: SizeUInt);

{ The run time takes a thread's variables from the system (some KB: a new
  thread's, and a host's thread's the first time it comes in; a program for
  Windows is the exception, there the system gives them) and what it does
  with no memory for them is end the process, or call itself until the
  stack is gone. RoomBegin asks for `size` bytes, gives them back and says
  whether they were there; until RoomEnd the other threads' requests that
  come through here and through poalast wait (QuietWait), so that they do
  not take them first. A host's own requests can still: the failure is left
  very rare, not impossible. Always both, whatever the answer. RoomBegin
  touches no thread variable. }
function RoomBegin(size: SizeUInt): Boolean;
procedure RoomEnd;
{ a moment, at most a few ms, while another thread is between the two }
procedure QuietWait;

type
  TGiveBack = function: Boolean;

var
  { > 0: a thread is between RoomBegin and RoomEnd }
  Quiet: LongInt = 0;
  { how many requests found no memory at all, in the whole process: what
    failed meanwhile, in a codec that says only "damaged", may be that }
  Refusals: LongInt = 0;
  { gives back some memory kept only for speed; False: there was none.
    Called from inside any request for memory, on any thread: it must not
    ask for any (poavb6 sets it) }
  OnGiveBack: TGiveBack = nil;

function GiveBack: Boolean;

const
  { a request larger than this may be one no moment has room for: a picture
    of hundreds of megapixels in a 32-bit process }
  ALWAYS_THERE = 64 shl 20;

threadvar
  { this thread's requests of no more than ALWAYS_THERE that found nothing:
    there is no memory now }
  ShortOf: LongInt;

{ a request for `size` bytes found nothing: counted }
procedure Refused(size: SizeUInt);

implementation

uses SysUtils{$ifdef unix}, BaseUnix{$endif}{$ifdef windows}, Windows{$endif};

procedure Refused(size: SizeUInt);
begin
  InterlockedIncrement(Refusals);
  if size <= ALWAYS_THERE then Inc(ShortOf);
end;

function GiveBack: Boolean;
begin
  Result := (OnGiveBack <> nil) and OnGiveBack();
end;

{$ifdef unix}
{ libc's: they keep errno where the thread always has it. FreePascal's is
  one of the variables in question }
function c_mmap(p: Pointer; size: SizeUInt; prot, flags, fd: LongInt; ofs: PtrInt): Pointer; cdecl;
  external 'c' name 'mmap';
function c_munmap(p: Pointer; size: SizeUInt): LongInt; cdecl; external 'c' name 'munmap';
function c_self: PtrUInt; cdecl; external 'c' name 'pthread_self';
function c_usleep(us: LongWord): LongInt; cdecl; external 'c' name 'usleep';

function Probe(size: SizeUInt): Boolean;
var
  p: Pointer;
begin
  p := c_mmap(nil, size, PROT_READ or PROT_WRITE, MAP_PRIVATE or MAP_ANONYMOUS, -1, 0);
  Result := p <> Pointer(-1);
  if Result then c_munmap(p, size);
end;

procedure Nap;
begin
  c_usleep(20);
end;

procedure Settle;
begin
  c_usleep(200);
end;
{$else}
function c_self: PtrUInt; inline;
begin
  Result := GetCurrentThreadId;
end;

function Probe(size: SizeUInt): Boolean;
var
  p: Pointer;
begin
  p := VirtualAlloc(nil, size, MEM_COMMIT or MEM_RESERVE, PAGE_READWRITE);
  Result := p <> nil;
  if Result then VirtualFree(p, 0, MEM_RELEASE);
end;

procedure Nap;
begin
  Windows.Sleep(0);
end;

procedure Settle;
begin
  Windows.Sleep(2);
end;
{$endif}

const
  PLENTY = 64 shl 20;

var
  gate: LongInt = 0;
  owner: PtrUInt = 0;     { whose turn it is, while Quiet > 0 }

function RoomBegin(size: SizeUInt): Boolean;
begin
  while InterlockedExchange(gate, 1) <> 0 do Nap;
  owner := c_self;
  InterlockedIncrement(Quiet);
  { plenty: nobody can take it all meanwhile }
  if Probe(size + PLENTY) then Exit(True);
  { little left: the requests already on their way first, then what is there }
  Settle;
  repeat
    Result := Probe(size);
  until Result or not GiveBack;
  if not Result then InterlockedIncrement(Refusals);
end;

procedure RoomEnd;
begin
  InterlockedDecrement(Quiet);
  InterlockedExchange(gate, 0);
end;

procedure QuietWait;
var
  i: Integer;
begin
  if owner = c_self then Exit;
  for i := 1 to 100 do
  begin
    if Quiet = 0 then Exit;
    Nap;
  end;
end;

function Ask(size: SizeUInt): PByte;
begin
{$ifdef windows}
  Result := VirtualAlloc(nil, size, MEM_COMMIT or MEM_RESERVE, PAGE_READWRITE);
{$else}
  Result := Fpmmap(nil, size, PROT_READ or PROT_WRITE, MAP_PRIVATE or MAP_ANONYMOUS, -1, 0);
  if Result = PByte(-1) then Result := nil;
{$endif}
end;

function SysZeros(size: SizeUInt): PByte;
begin
  if Quiet <> 0 then QuietWait;
  repeat
    Result := Ask(size);
  until (Result <> nil) or not GiveBack;
  if Result = nil then
  begin
    Refused(size);
    OutOfMemoryError;
  end;
end;

procedure SysRelease(p: PByte; size: SizeUInt);
begin
  if p = nil then Exit;
{$ifdef windows}
  if size > 0 then VirtualFree(p, 0, MEM_RELEASE);
{$else}
  Fpmunmap(p, size);
{$endif}
end;

end.
