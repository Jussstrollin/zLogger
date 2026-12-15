#!/bin/bash

if ! command -v gum > /dev/null; then
    echo -e "gum Could be found, please install with your distro's package manager : \n example: arch \n \"sudo pacman -S gum\""
    echo "it is also possible to remove gum if you dont need it!"
    exit 3
fi

if ! command -v zlint > /dev/null; then
    echo -e "zlint could not be found, please install with you distro's package manager : \n example: arch \n \"paru zlint\""
    echo "it is also possible to just remove zint on this compile script if you dont need it!"
    exit 4
fi

# DONT FORGET TO CHANGE ME
cd "$HOME/Projects/Zig/zLogger/" || exit 1;

ZigOut="./zig-out/bin/ZigLogger"
ZigExe="./ZigLogger"

if gum spin --title="Building.." --show-error -- zig build; then
    echo "Success!"
else
    echo -e "failed!"
    exit 2
fi

if [ ! -f "$ZigOut" ]; then
    echo "Output Binary could not be found!"
fi

if [ ! -f "$ZigExe" ]; then
    if gum spin --title="Making Symbolic Link.." --show-error -- ln -s "$ZigOut" "$ZigExe"; then
	echo "Successfully linked!"
    else 
	echo -e "Faild to linK! : \n"
    fi

    if [ ! -x "$ZigExe" ]; then
	if gum spiner --title="Turning to executable" --show-error -- chmod +x "$ZigExe"; then
	    echo "Successfully made executable!"
	fi
    else
	echo -e "Failed to make executable due to : \n"
    fi
fi


zlint ./ | gum pager


