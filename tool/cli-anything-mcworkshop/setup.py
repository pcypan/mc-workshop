from setuptools import find_packages, setup

setup(
    name="cli-anything-mcworkshop",
    version="0.3.0",
    description="CLI-Anything harness for real-machine testing MC Mod Workshop",
    packages=find_packages(),
    install_requires=["click>=8.0", "Pillow>=10.0"],
    python_requires=">=3.10",
    entry_points={
        "console_scripts": [
            "cli-anything-mcworkshop=cli_anything.mcworkshop.mcworkshop_cli:cli",
        ]
    },
)
