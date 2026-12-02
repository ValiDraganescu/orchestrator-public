module example.com/service

go 1.22

toolchain go1.22.4

require (
	github.com/gin-gonic/gin v1.9.1
	golang.org/x/crypto v0.17.0 // indirect
	github.com/old/dep v1.0.0
	github.com/local/dep v0.1.0
)

require github.com/single/line v2.0.0+incompatible

replace github.com/old/dep => github.com/new/dep v1.2.3

replace github.com/local/dep => ../dep

exclude github.com/gin-gonic/gin v1.9.0
