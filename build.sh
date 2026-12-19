#!/bin/bash
set -x

main() {
    gitdir=$(pwd)
    clang_root=$(pwd)/clang_root
    buildroot=$(pwd)
    srcdir=$(pwd)/src_packages
    local target=$1
    compiler=$2
    simple_package=$3

    prepare
    if [ "$target" == "32" ]; then
        package "32" 
    elif [ "$target" == "64" ]; then
        package "64"
    elif [ "$target" == "64-v3" ]; then
        package "64-v3"
    elif [ "$target" == "aarch64" ]; then
        package "aarch64"
    elif [ "$target" == "all-64" ]; then
        package "64"
        package "64-v3"
        package "aarch64"
    else [ "$target" == "all" ];
        package "32"
        package "64"
        package "64-v3"
        package "aarch64"
    fi
    rm -rf ./release/mpv-packaging-master
}

package() {
    local bit=$1
    if [ $bit == "32" ]; then
        local arch="i686"
    elif [ $bit == "64" ]; then
        local arch="x86_64"
    elif [ $bit == "64-v3" ]; then
        local arch="x86_64"
        local gcc_arch="-DGCC_ARCH=x86-64-v3"
        local x86_64_level="-v3"
    elif [ $bit == "aarch64" ]; then
        local arch="aarch64"
    fi

    build $bit $arch $gcc_arch
    zip $bit $arch $x86_64_level
    sudo rm -rf $buildroot/build$bit/mpv-*
    sudo chmod -R a+rwx $buildroot/build$bit
}

build() {
    local bit=$1
    local arch=$2
    local gcc_arch=$3
    
    if [ "$compiler" == "clang" ]; then
        clang_option=(-DCMAKE_INSTALL_PREFIX=$clang_root -DMINGW_INSTALL_PREFIX=$buildroot/build$bit/install/$arch-w64-mingw32 -DCLANG_PACKAGES_LTO=ON)
    fi
    if [ "${SLIM_SKIP_SYNC:-0}" = "1" ]; then
        # hide .git in cached sources so CMake regenerates the same step graph as the cached build (no new check-git steps)
        find $srcdir -mindepth 2 -maxdepth 2 -name .git -exec sh -c 'mv "$1" "$1.hidden"' _ {} \;
        cmake -Wno-dev --fresh -DTARGET_ARCH=$arch-w64-mingw32 $gcc_arch -DCOMPILER_TOOLCHAIN=$compiler "${clang_option[@]}" $extra_option -DENABLE_CCACHE=ON -DSINGLE_SOURCE_LOCATION=$srcdir -DRUSTUP_LOCATION=$buildroot/install_rustup -G Ninja -H$gitdir -B$buildroot/build$bit
        find $srcdir -mindepth 2 -maxdepth 2 -name .git.hidden -exec sh -c 'mv "$1" "${1%.hidden}"' _ {} \;
    else
        cmake -Wno-dev --fresh -DTARGET_ARCH=$arch-w64-mingw32 $gcc_arch -DCOMPILER_TOOLCHAIN=$compiler "${clang_option[@]}" $extra_option -DENABLE_CCACHE=ON -DSINGLE_SOURCE_LOCATION=$srcdir -DRUSTUP_LOCATION=$buildroot/install_rustup -G Ninja -H$gitdir -B$buildroot/build$bit
    fi

    if [ -f "$gitdir/../slim-libmpv.patch" ]; then
        grep -q -- '-Djavascript=disabled' "$gitdir/packages/mpv.cmake" || { echo 'ERROR: slim mpv.cmake patch missing'; exit 1; }
        grep -q -- '-Dvulkan=disabled' "$gitdir/packages/libplacebo.cmake" || { echo 'ERROR: slim libplacebo.cmake patch missing'; exit 1; }
        grep -q -- '--disable-encoders' "$gitdir/packages/ffmpeg.cmake" || { echo 'ERROR: slim ffmpeg.cmake patch missing'; exit 1; }
        echo 'slim patches verified in working tree'
    fi

    if [ "${SLIM_SKIP_SYNC:-0}" != "1" ]; then
        ninja -C $buildroot/build$bit download || true
    fi

    if [ "$compiler" == "gcc" ] && [ ! -f "$buildroot/build$bit/install/bin/cross-gcc" ]; then
        ninja -C $buildroot/build$bit gcc && rm -rf $buildroot/build$bit/toolchain
    elif [ "$compiler" == "clang" ] && [ ! "$(ls -A $clang_root/bin/clang)" ]; then
        ninja -C $buildroot/build$bit llvm && ninja -C $buildroot/build$bit llvm-clang
    fi

    if [[ ! "$(ls -A $buildroot/install_rustup/.cargo/bin)" ]]; then
        ninja -C $buildroot/build$bit rustup-fullclean
        ninja -C $buildroot/build$bit rustup
    fi
    if [ "${SLIM_SKIP_SYNC:-0}" != "1" ]; then
        ninja -C $buildroot/build$bit update || true
        ninja -C $buildroot/build$bit mpv-fullclean || true
    else
        for p in ${SLIM_REBUILD_PKGS:-ffmpeg libplacebo mpv}; do
            rm -rf $buildroot/build$bit/packages/$p-prefix/src/$p-build
            mkdir -p $buildroot/build$bit/packages/$p-prefix/src/$p-build
            rm -f $buildroot/build$bit/packages/$p-prefix/src/$p-stamp/$p-configure \
                  $buildroot/build$bit/packages/$p-prefix/src/$p-stamp/$p-build \
                  $buildroot/build$bit/packages/$p-prefix/src/$p-stamp/$p-install \
                  $buildroot/build$bit/packages/$p-prefix/src/$p-stamp/$p-force-meson-configure \
                  $buildroot/build$bit/packages/$p-prefix/src/$p-stamp/$p-strip-binary \
                  $buildroot/build$bit/packages/$p-prefix/src/$p-stamp/$p-copy-binary \
                  $buildroot/build$bit/packages/$p-prefix/src/$p-stamp/$p-copy-package-dir \
                  $buildroot/build$bit/packages/$p-prefix/src/$p-stamp/$p-postremovebuild 2>/dev/null || true
        done
        # restored sources may be newer than restored build stamps: backdate sources so untouched packages stay built
        find $srcdir -not -path '*/.git/*' -exec touch -h -d '2020-01-01' {} + 2>/dev/null || true
        echo '--- ninja dry-run explain ---'
        ninja -C $buildroot/build$bit -d explain -n mpv 2>&1 | head -400 || true
        echo '--- end dry-run ---'
    fi
    
    ninja -C $buildroot/build$bit mpv

    if [ -n "$(find $buildroot/build$bit -maxdepth 1 -type d -name "mpv*$arch*" -print -quit)" ] ; then
        echo "Successfully compiled $bit-bit. Continue"
    else
        echo "Failed compiled $bit-bit. Stop"
        exit 1
    fi
    
    ninja -C $buildroot/build$bit cargo-clean
}

zip() {
    local bit=$1
    local arch=$2
    local x86_64_level=$3

    mv $buildroot/build$bit/mpv-* $gitdir/release
    if [ "$simple_package" != "true" ]; then
        cd $gitdir/release/mpv-packaging-master
        cp -r ./mpv-root/* ../mpv-$arch$x86_64_level*
    fi
    cd $gitdir/release
    for dir in ./mpv*$arch$x86_64_level*; do
        if [ -d $dir ]; then
            7z a -m0=lzma2 -mx=9 -ms=on $dir.7z $dir/* -x!*.7z
            rm -rf $dir
        fi
    done
    cd ..
}

download_mpv_package() {
    local package_url="https://codeload.github.com/zhongfly/mpv-packaging/zip/master"
    if [ -e mpv-packaging.zip ]; then
        echo "Package exists. Check if it is newer.."
        remote_commit=$(git ls-remote https://github.com/zhongfly/mpv-packaging.git master | awk '{print $1;}')
        local_commit=$(unzip -z mpv-packaging.zip | tail +2)
        if [ "$remote_commit" != "$local_commit" ]; then
            wget -qO mpv-packaging.zip $package_url
        fi
    else
        wget -qO mpv-packaging.zip $package_url
    fi
    unzip -o mpv-packaging.zip
}

prepare() {
    mkdir -p ./release
    if [ "$simple_package" != "true" ]; then
        cd ./release
        download_mpv_package
        cd ./mpv-packaging-master
        cd ../..
    fi
}

while getopts t:c:s:e: flag
do
    case "${flag}" in
        t) target=${OPTARG};;
        c) compiler=${OPTARG};;
        s) simple_package=${OPTARG};;
        e) extra_option=${OPTARG};;
    esac
done

main "${target:-all-64}" "${compiler:-gcc}" "${simple_package:-false}"
