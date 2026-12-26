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

implementation

uses SysUtils{$ifdef unix}, BaseUnix{$endif}{$ifdef windows}, Windows{$endif};

function SysZeros(size: SizeUInt): PByte;
begin
{$ifdef windows}
  Result := VirtualAlloc(nil, size, MEM_COMMIT or MEM_RESERVE, PAGE_READWRITE);
{$else}
  Result := Fpmmap(nil, size, PROT_READ or PROT_WRITE, MAP_PRIVATE or MAP_ANONYMOUS, -1, 0);
  if Result = PByte(-1) then Result := nil;
{$endif}
  if Result = nil then raise EOutOfMemory.Create('the system gives no memory');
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
