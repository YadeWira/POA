{ Format 6's Vorbis packets: poavb6.h, poavb6m.h and poavb6c.h (in
  poacore.c) read, model and write them whole; here, their memory and
  their calls.

  The model goes on from one stream of the file to the next. A stream's
  headers are read when its first audio packet comes, and one stream's at
  a time are kept: the streams are coded one after another. Integers only:
  the same bytes on every platform.

  A model is 17 MB of tables, and a setup takes milliseconds to read: more
  than coding a short sound. When a file ends they are kept (at most
  VB6_KEPT of them, until the program ends or the library is unloaded) for
  the next one that comes, on any thread: the model is made as new, and the
  setup serves again if the headers are the same. }
unit poavb6;

{$I poa.inc}

interface

uses SysUtils, poacm{$ifdef unix}, BaseUnix{$endif}{$ifdef windows}, Windows{$endif};

const
  VB6_KEPT = {$ifdef CPU64}16{$else}2{$endif};

type
  { a model and a setup: what is kept from one file to the next }
  TVb6Mem = record
    Model, Setup: PByte;
    SetupSize: SizeUInt;
    Id, Su: TBytes;               { the headers Setup was made from }
    First: Int64;                 { the memory a setup is tried with }
    Good: Boolean;                { the headers were read }
  end;

  TVb6 = class
  private
    M: TVb6Mem;
    Room: LongInt;                { the most bytes the packet checked takes coded }
  public
    Ready: Boolean;               { the headers were read: packets can be }
    destructor Destroy; override;
    { the stream's ident and setup headers; as the last ones, nothing is done }
    procedure SetHeaders(const aId, aSu: TBytes);
    { encoding: whether the packet is read to its end. Its symbols are kept
      for Encode, which is given the same packet }
    function Check(const pk: TBytes): Boolean;
    procedure Encode(var Ac: TArith; const pk: TBytes);
    { the packet's bytes at p, there until the next call, and their count }
    function Decode(var Ac: TArith; out p: PByte): LongInt;
  end;

{ gives back the memory of the models nobody uses, but for keep of them }
procedure Vb6Trim(keep: Integer);

implementation

const
  SETUP_FIRST = 1 shl 20;         { a setup's memory: tried with this or what the last one took, then 4 times as much }
  SETUP_MAX = 1 shl 27;

function poa_v6_size: Int64; cdecl; external;
procedure poa_v6_init(m: PByte); cdecl; external;
procedure poa_v6_reset(m: PByte); cdecl; external;
function poa_v6_setup(m, mem: PByte; cap: Int64; id: PByte; idn: LongInt; su: PByte; sun: LongInt): LongInt; cdecl; external;
function poa_v6_used(mem: PByte): Int64; cdecl; external;
function poa_v6_check(mem, p: PByte; n: LongInt): LongInt; cdecl; external;
function poa_v6_encode(m, mem: PByte; var a: TArCore; p: PByte; n: LongInt): LongInt; cdecl; external;
function poa_v6_decode(m, mem: PByte; var a: TArCore; out o: PByte): LongInt; cdecl; external;

{ zeros from the system, aligned to a page: what is never touched takes no
  memory (a short sound leaves a third of the model so) }
function SysZeros(size: SizeUInt): PByte;
begin
{$ifdef windows}
  Result := VirtualAlloc(nil, size, MEM_COMMIT or MEM_RESERVE, PAGE_READWRITE);
{$else}
  Result := Fpmmap(nil, size, PROT_READ or PROT_WRITE, MAP_PRIVATE or MAP_ANONYMOUS, -1, 0);
  if Result = PByte(-1) then Result := nil;
{$endif}
  if Result = nil then raise EOutOfMemory.Create('no memory for the Vorbis model');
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

function SameBytes(const a, b: TBytes): Boolean;
begin
  Result := (Length(a) = Length(b)) and ((Length(a) = 0) or (CompareByte(a[0], b[0], Length(a)) = 0));
end;

var
  Kept: array[0..VB6_KEPT - 1] of TVb6Mem;
  KeptN: Integer = 0;
  KeptLock: TRTLCriticalSection;

procedure Release(var x: TVb6Mem);
begin
  SysRelease(x.Setup, x.SetupSize);
  SysRelease(x.Model, poa_v6_size);
  x := Default(TVb6Mem);
end;

{ a model as new: one of those kept, the one with these headers if there
  is one, or else the last }
function Take(const aId, aSu: TBytes): TVb6Mem;
var
  i, k: Integer;
begin
  Result := Default(TVb6Mem);
  EnterCriticalSection(KeptLock);
  try
    if KeptN > 0 then
    begin
      k := KeptN - 1;
      for i := KeptN - 1 downto 0 do
        if SameBytes(Kept[i].Su, aSu) and SameBytes(Kept[i].Id, aId) then
        begin
          k := i;
          Break;
        end;
      Result := Kept[k];
      Dec(KeptN);
      Kept[k] := Kept[KeptN];
      Kept[KeptN] := Default(TVb6Mem);
    end;
  finally
    LeaveCriticalSection(KeptLock);
  end;
  if Result.Model <> nil then
  begin
    poa_v6_reset(Result.Model);
    Exit;
  end;
  Result.Model := SysZeros(poa_v6_size);
  poa_v6_init(Result.Model);
  Result.First := SETUP_FIRST;
end;

procedure Vb6Trim(keep: Integer);
var
  x: TVb6Mem;
begin
  repeat
    x := Default(TVb6Mem);
    EnterCriticalSection(KeptLock);
    if KeptN > keep then
    begin
      Dec(KeptN);
      x := Kept[KeptN];
      Kept[KeptN] := Default(TVb6Mem);
    end;
    LeaveCriticalSection(KeptLock);
    if x.Model = nil then Break;
    Release(x);
  until False;
end;

destructor TVb6.Destroy;
begin
  if M.Model <> nil then
  begin
    EnterCriticalSection(KeptLock);
    if KeptN < VB6_KEPT then
    begin
      Kept[KeptN] := M;
      Inc(KeptN);
      M := Default(TVb6Mem);
    end;
    LeaveCriticalSection(KeptLock);
    Release(M);
  end;
  inherited Destroy;
end;

procedure TVb6.SetHeaders(const aId, aSu: TBytes);
var
  cap: Int64;
  r: LongInt;
begin
  if M.Model = nil then M := Take(aId, aSu);
  if (M.Id <> nil) and SameBytes(M.Id, aId) and SameBytes(M.Su, aSu) then
  begin
    Ready := M.Good;
    Exit;
  end;
  Ready := False;
  M.Good := False;
  M.Id := nil;
  M.Su := nil;
  if (Length(aId) = 0) or (Length(aSu) = 0) then Exit;
  cap := M.First;
  repeat
    if cap > SETUP_MAX then cap := SETUP_MAX;
    SysRelease(M.Setup, M.SetupSize);
    M.Setup := nil;
    M.Setup := SysZeros(cap);
    M.SetupSize := cap;
    r := poa_v6_setup(M.Model, M.Setup, cap, @aId[0], Length(aId), @aSu[0], Length(aSu));
    if (r >= 0) or (cap = SETUP_MAX) then Break;
    cap := cap * 4;
  until False;
  M.First := poa_v6_used(M.Setup);
  if M.First < SETUP_FIRST then M.First := SETUP_FIRST;
  M.Id := aId;
  M.Su := aSu;
  M.Good := r = 1;
  Ready := M.Good;
end;

function TVb6.Check(const pk: TBytes): Boolean;
begin
  Room := poa_v6_check(M.Setup, @pk[0], Length(pk));
  Result := Room > 0;
end;

procedure TVb6.Encode(var Ac: TArith; const pk: TBytes);
var
  ar: TArCore;
begin
  Ac.ToC(ar, Room);
  if poa_v6_encode(M.Model, M.Setup, ar, @pk[0], Length(pk)) = 0 then
    raise EPoaFormat.Create('a Vorbis packet was not coded');
  Ac.FromC(ar);
end;

function TVb6.Decode(var Ac: TArith; out p: PByte): LongInt;
var
  ar: TArCore;
begin
  p := nil;
  Ac.ToC(ar, 0);
  Result := poa_v6_decode(M.Model, M.Setup, ar, p);
  Ac.FromC(ar);
  if Result < 1 then raise EPoaFormat.Create('damaged stream (Vorbis packet)');
end;

initialization
  InitCriticalSection(KeptLock);

finalization
  Vb6Trim(0);
  DoneCriticalSection(KeptLock);
end.
