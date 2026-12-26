{ Format 6's Speex packets: poasx6.h and poasx6c.h (in poacore.c) read, model
  and write them; here, their memory and the calls. Integers only: the same
  bytes on every platform. }
unit poasx6;

{$I poa.inc}

interface

uses SysUtils, poacm;

type
  TSx6 = class
  private
    Buf, M: Pointer;
    Fpp: LongInt;
  public
    { ABits: log2 of the tables' places, 14 to 20 }
    constructor Create(ABits: LongInt);
    destructor Destroy; override;
    { a stream's mode (0 narrowband, 1 wideband, 2 ultra-wideband) and frames
      a packet; what was learnt before stays }
    procedure Stream(AMode, AFpp: LongInt);
    { encoding: whether all of the packet is known; its fields are kept }
    function Read(const Pk: TBytes): Boolean;
    { that packet coded, or one of Length(Pk) bytes decoded into Pk (zeros):
      the bytes its fields take. Raises EPoaFormat }
    function Encode(var Ac: TArith; Len: LongInt): LongInt;
    function Decode(var Ac: TArith; var Pk: TBytes): LongInt;
  end;

implementation

function poa_s6_size(bits: LongInt): Int64; cdecl; external;
procedure poa_s6_init(m: Pointer; bits: LongInt); cdecl; external;
procedure poa_s6_stream(m: Pointer; mode, fpp: LongInt); cdecl; external;
function poa_s6_read(m: Pointer; p: PByte; len: LongInt): LongInt; cdecl; external;
function poa_s6_code(m: Pointer; var a: TArCore; p: PByte; len: LongInt): LongInt; cdecl; external;

constructor TSx6.Create(ABits: LongInt);
begin
  inherited Create;
  if ABits < 14 then ABits := 14 else if ABits > 20 then ABits := 20;
  Buf := AllocMem(poa_s6_size(ABits) + 64);
  M := Align(Buf, 64);
  poa_s6_init(M, ABits);
end;

destructor TSx6.Destroy;
begin
  if Buf <> nil then FreeMem(Buf);
  inherited Destroy;
end;

procedure TSx6.Stream(AMode, AFpp: LongInt);
begin
  Fpp := AFpp;
  poa_s6_stream(M, AMode, AFpp);
end;

function TSx6.Read(const Pk: TBytes): Boolean;
begin
  Result := (Length(Pk) > 0) and (poa_s6_read(M, @Pk[0], Length(Pk)) <> 0);
end;

function TSx6.Encode(var Ac: TArith; Len: LongInt): LongInt;
var ar: TArCore;
begin
  { a decision a bit of the packet, and a flag or two a frame that may not
    be in it, of 11 bits the dearest }
  Ac.ToC(ar, 16 * Int64(Len) + 4 * Fpp + 64);
  Result := poa_s6_code(M, ar, nil, Len);
  if Result < 0 then raise EPoaFormat.Create('a Speex packet did not go through its model');
  Ac.FromC(ar);
end;

function TSx6.Decode(var Ac: TArith; var Pk: TBytes): LongInt;
var ar: TArCore;
begin
  Ac.ToC(ar, 0);
  Result := poa_s6_code(M, ar, @Pk[0], Length(Pk));
  if Result < 0 then raise EPoaFormat.Create('damaged stream (Speex packet)');
  Ac.FromC(ar);
end;

end.
