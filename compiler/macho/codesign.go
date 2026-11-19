package macho

// Ad-hoc code signatures: an embedded-signature SuperBlob holding one
// CodeDirectory with a SHA-256 hash of each 4 KB page of the file before
// the signature, as ld64 writes for `-adhoc_codesign` (and Go's linker for
// darwin). No certificate is involved; the kernel checks the page hashes.

import (
	"crypto/sha256"
	"encoding/binary"
)

const (
	csMagicEmbedded   = 0xfade0cc0
	csMagicCodeDir    = 0xfade0c02
	csSlotCodeDir     = 0
	csHashSHA256      = 2
	csAdhoc           = 0x2
	csLinkerSigned    = 0x20000
	csExecSegMainBin  = 0x1
	csPageBits        = 12
	csPageSize        = 1 << csPageBits
	superBlobSize     = 12
	blobIndexSize     = 8
	codeDirectorySize = 88
	csVersion         = 0x20400 // with the exec segment fields
)

// signatureSize is the size of the signature for a file of codeLimit bytes.
func signatureSize(codeLimit int64, id string) int64 {
	nhash := (codeLimit + csPageSize - 1) / csPageSize
	return superBlobSize + blobIndexSize + codeDirectorySize + int64(len(id)) + 1 + nhash*sha256.Size
}

// sign returns the signature of data (the whole file before it); textSize
// is the size of the __TEXT segment, which starts at offset 0.
func sign(data []byte, id string, textSize int64) []byte {
	codeLimit := int64(len(data))
	nhash := (codeLimit + csPageSize - 1) / csPageSize
	size := signatureSize(codeLimit, id)
	out := make([]byte, size)
	be := binary.BigEndian
	be.PutUint32(out[0:], csMagicEmbedded)
	be.PutUint32(out[4:], uint32(size))
	be.PutUint32(out[8:], 1)
	be.PutUint32(out[12:], csSlotCodeDir)
	be.PutUint32(out[16:], superBlobSize+blobIndexSize)
	cd := out[superBlobSize+blobIndexSize:]
	identOff := uint32(codeDirectorySize)
	hashOff := identOff + uint32(len(id)) + 1
	be.PutUint32(cd[0:], csMagicCodeDir)
	be.PutUint32(cd[4:], uint32(len(cd)))
	be.PutUint32(cd[8:], csVersion)
	be.PutUint32(cd[12:], csAdhoc|csLinkerSigned)
	be.PutUint32(cd[16:], hashOff)
	be.PutUint32(cd[20:], identOff)
	be.PutUint32(cd[24:], 0) // special slots
	be.PutUint32(cd[28:], uint32(nhash))
	be.PutUint32(cd[32:], uint32(codeLimit))
	cd[36] = sha256.Size
	cd[37] = csHashSHA256
	cd[38] = 0 // platform
	cd[39] = csPageBits
	// 40: spare2, 44: scatter, 48: team, 52: spare3, 56: codeLimit64 (all 0)
	be.PutUint64(cd[64:], 0)                // exec segment base: __TEXT at offset 0
	be.PutUint64(cd[72:], uint64(textSize)) // exec segment limit
	be.PutUint64(cd[80:], csExecSegMainBin)
	copy(cd[identOff:], id)
	for i := int64(0); i < nhash; i++ {
		end := (i + 1) * csPageSize
		if end > codeLimit {
			end = codeLimit
		}
		sum := sha256.Sum256(data[i*csPageSize : end])
		copy(cd[int64(hashOff)+i*sha256.Size:], sum[:])
	}
	return out
}
