{ Format 6's Theora frames: poath6.h and poath6m.h (in poacore.c) read,
  model, rebuild and write them; here, their memory and their calls.

  poath6.h reads a frame's packet to its symbols and writes it back.
  poath6m.h codes the symbols, block by block, and rebuilds the picture as
  a Theora decoder does, on both sides: a block is coded knowing its
  prediction from the pictures before and the pixels around it. Integers
  only: the same bytes on every platform. }
unit poath6;

{$I poa.inc}

interface

uses SysUtils, poacm;

type
  { one stream's reader, model and pictures }
  TTh6 = class
  private
    HeadBuf, MemBuf: Pointer;
    Head, Mem: PByte;
    Room: LongInt;                { the most bytes the frame checked takes coded }
  public
    Out: array of Byte;           { the frame Decode wrote }
    Ready: Boolean;               { the headers were read: frames can be }
    { id, su: the stream's ident and setup headers; bits: of the model's
      tables, 12 to 16 }
    constructor Create(const id, su: TBytes; bits: Integer);
    destructor Destroy; override;
    { encoding: whether the frame comes back exact. Its symbols are kept
      for Encode }
    function Check(const pk: TBytes): Boolean;
    { both give the bytes the frame's symbols take (more than the packet
      has when its last ones are zeros it leaves out); Decode, -1 on a
      damaged stream }
    function Encode(var Ac: TArith): LongInt;
    function Decode(var Ac: TArith; len: LongInt): LongInt;
  end;

implementation

const
  T6_OVER = 65536 + 64;           { T6_MAXOVER in bytes, and the writer's spare }

function poa_t6_head: Int64; cdecl; external;
function poa_t6_setup(head, id: PByte; idn: LongInt; su: PByte; sun, bits: LongInt): Int64; cdecl; external;
procedure poa_t6_start(head, mem: PByte; bits: LongInt); cdecl; external;
function poa_t6_check(head, p: PByte; len: LongInt; o: PByte; cap: LongInt): LongInt; cdecl; external;
function poa_t6_code(head: PByte; var a: TArCore; o: PByte; cap: LongInt): LongInt; cdecl; external;

function Align64(p: Pointer): PByte;
begin
  Result := PByte((PtrUInt(p) + 63) and not PtrUInt(63));
end;

constructor TTh6.Create(const id, su: TBytes; bits: Integer);
var
  n: Int64;
begin
  inherited Create;
  if (Length(id) = 0) or (Length(su) = 0) then Exit;
  if bits < 12 then bits := 12;
  if bits > 16 then bits := 16;
  HeadBuf := AllocMem(poa_t6_head + 64);
  Head := Align64(HeadBuf);
  n := poa_t6_setup(Head, @id[0], Length(id), @su[0], Length(su), bits);
  if n <= 0 then Exit;
  MemBuf := AllocMem(n + 64);
  Mem := Align64(MemBuf);
  poa_t6_start(Head, Mem, bits);
  Ready := True;
end;

destructor TTh6.Destroy;
begin
  if MemBuf <> nil then FreeMem(MemBuf);
  if HeadBuf <> nil then FreeMem(HeadBuf);
  inherited Destroy;
end;

function TTh6.Check(const pk: TBytes): Boolean;
begin
  if Length(Out) < Length(pk) + T6_OVER then SetLength(Out, Length(pk) + T6_OVER);
  Room := poa_t6_check(Head, @pk[0], Length(pk), @Out[0], Length(Out));
  Result := Room <> 0;
end;

function TTh6.Encode(var Ac: TArith): LongInt;
var
  ar: TArCore;
begin
  Ac.ToC(ar, Room);
  Result := poa_t6_code(Head, ar, nil, 0);
  Ac.FromC(ar);
end;

function TTh6.Decode(var Ac: TArith; len: LongInt): LongInt;
var
  ar: TArCore;
begin
  if Length(Out) < len + T6_OVER then SetLength(Out, len + T6_OVER);
  Ac.ToC(ar, 0);
  Result := poa_t6_code(Head, ar, @Out[0], Length(Out));
  Ac.FromC(ar);
end;

end.
