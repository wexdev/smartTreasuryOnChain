// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "lib/foundry-chainlink-toolkit/src/interfaces/feeds/AggregatorV3Interface.sol";

interface IComplianceOracle {
    function isCompliant(address recipient) external view returns (bool, string memory);
}

contract SmartEnergyGlobalTreasury {
    // Admin role.
    address public admin;

    modifier onlyAdmin() {
	_onlyAdmin();
	_;
    }
            
    function _onlyAdmin() internal {
	require(msg.sender == admin, "Only admin can call this function");
    }

    // Stablecoins :
    IERC20 public usdc;
    IERC20 public eurc;

    // Compliance and tax :
    IComplianceOracle public complianceOracle;
    address public taxAuthorityWallet;
    uint256 public taxRate = 15; // 15% tax rate

    // Yield Protocols :
    address public aavePool;
    address public compoundPool;

    // FX Oracle (Chainlink) :
    AggregatorV3Interface public usdEurFeed;

    // Treasury balances :
    uint256 public usdcBalance;
    uint256 public eurcBalance;

    // Subsidiary definition :
    struct Subsidiary {
        address wallet;
        string name;
        bool isActive;
        uint256 depositedUSDC;
        uint256 depositedEURC;
    }
    mapping(address => Subsidiary) public subsidiaries;

    // Events :
    event FundsDeposited(address indexed subsidiary, uint256 amount, string currency);
    event FXConversion(address indexed requester, uint256 usdcAmount, uint256 eurcAmount);
    event PaymentProcessed(address indexed recipient, uint256 amount, string currency);
    event YieldAllocated(uint256 amount, string protocol);
    event ComplianceViolation(address indexed requester, string reason);
    event AdminChanged(address oldAdmin, address newAdmin);

    constructor(
        address _usdc,
        address _eurc,
        address _complianceOracle,
        address _taxWallet,
        address _aavePool,
        address _compoundPool,
        address _usdEurFeed,
        address _admin
    ) {
        usdc = IERC20(_usdc);
        eurc = IERC20(_eurc);
        complianceOracle = IComplianceOracle(_complianceOracle);
        taxAuthorityWallet = _taxWallet;
        aavePool = _aavePool;
        compoundPool = _compoundPool;
        usdEurFeed = AggregatorV3Interface(_usdEurFeed);
        admin = _admin;
    }

    // Admin functions.
    function changeAdmin(address newAdmin) external onlyAdmin {
        emit AdminChanged(admin, newAdmin);
        admin = newAdmin;
    }

    // Subsidiary management.
    function registerSubsidiary(address _wallet, string memory _name) external onlyAdmin {
        subsidiaries[_wallet] = Subsidiary({
            wallet: _wallet,
            name: _name,
            isActive: true,
            depositedUSDC: 0,
            depositedEURC: 0
        });
    }

    // Deposit funds.
    function depositFunds(uint256 _usdcAmount, uint256 _eurcAmount) external {
        Subsidiary storage sub = subsidiaries[msg.sender];
        require(sub.isActive, "Subsidiary not active");

        if (_usdcAmount > 0) {
            usdc.transferFrom(msg.sender, address(this), _usdcAmount);
            usdcBalance += _usdcAmount;
            sub.depositedUSDC += _usdcAmount;
            emit FundsDeposited(msg.sender, _usdcAmount, "USDC");
        }
        if (_eurcAmount > 0) {
            eurc.transferFrom(msg.sender, address(this), _eurcAmount);
            eurcBalance += _eurcAmount;
            sub.depositedEURC += _eurcAmount;
            emit FundsDeposited(msg.sender, _eurcAmount, "EURC");
        }
        _allocateToYield();
    }

    // FX conversion.
    function convertCurrency(uint256 _amount, bool _fromUSDC) external onlyAdmin {
        require(_amount > 0, "Amount must be > 0");

        if (_fromUSDC) {
            require(usdcBalance >= _amount, "Insufficient USDC");
            (, int256 exchangeRate, , , ) = usdEurFeed.latestRoundData();
            uint256 eurcAmount = (_amount * 1e18) / uint256(exchangeRate);
            usdcBalance -= _amount;
            eurcBalance += eurcAmount;
            emit FXConversion(msg.sender, _amount, eurcAmount);
        } else {
            require(eurcBalance >= _amount, "Insufficient EURC");
            (, int256 exchangeRate, , , ) = usdEurFeed.latestRoundData();
            uint256 usdcAmount = (_amount * uint256(exchangeRate)) / 1e18;
            eurcBalance -= _amount;
            usdcBalance += usdcAmount;
            emit FXConversion(msg.sender, usdcAmount, _amount);
        }
    }

    // Process payment.
    function processPayment(
        address _recipient,
        uint256 _amount,
        bool _useEURC
    ) external {
        (bool isCompliant, string memory reason) = complianceOracle.isCompliant(_recipient);
        require(isCompliant, reason);

        if (_useEURC) {
            require(eurcBalance >= _amount, "Insufficient EURC");
            eurcBalance -= _amount;
            uint256 taxAmount = (_amount * taxRate) / 100;
            uint256 netAmount = _amount - taxAmount;
            eurc.transfer(_recipient, netAmount);
            eurc.transfer(taxAuthorityWallet, taxAmount);
            emit PaymentProcessed(_recipient, netAmount, "EURC");
        } else {
            require(usdcBalance >= _amount, "Insufficient USDC");
            usdcBalance -= _amount;
            uint256 taxAmount = (_amount * taxRate) / 100;
            uint256 netAmount = _amount - taxAmount;
            usdc.transfer(_recipient, netAmount);
            usdc.transfer(taxAuthorityWallet, taxAmount);
            emit PaymentProcessed(_recipient, netAmount, "USDC");
        }
        _allocateToYield();
    }

    // Yield allocation.
    function _allocateToYield() internal {
        uint256 totalUSDC = usdcBalance;
        uint256 totalEURC = eurcBalance;

        uint256 usdcToAllocate = (totalUSDC * 50) / 100;
        if (usdcToAllocate > 0 && totalUSDC > 0) {
            usdcBalance -= usdcToAllocate;
            IERC20(usdc).transfer(aavePool, usdcToAllocate / 2);
            IERC20(usdc).transfer(compoundPool, usdcToAllocate / 2);
            emit YieldAllocated(usdcToAllocate, "Aave/Compound");
        }

        uint256 eurcToAllocate = (totalEURC * 50) / 100;
        if (eurcToAllocate > 0 && totalEURC > 0) {
            eurcBalance -= eurcToAllocate;
            IERC20(eurc).transfer(aavePool, eurcToAllocate / 2);
            IERC20(eurc).transfer(compoundPool, eurcToAllocate / 2);
            emit YieldAllocated(eurcToAllocate, "Aave/Compound");
        }
    }

    // Compliance check.
    function _checkCompliance(address _recipient)
        internal
        view
        returns (bool, string memory)
    {
        return complianceOracle.isCompliant(_recipient);
    }
}
